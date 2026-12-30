import type { Adapter, ChatInstance, WebhookOptions } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";
import type {
  CredentialProvider,
  CredentialRef,
  CredentialSubject,
  CredentialToken,
} from "../credentials/provider.ts";
import type { DrainResult, InboundHandler } from "./inbound.ts";
import type { ChatInboundStore, ChatWebhookSink } from "./store.ts";

import { isRecord } from "../core/block-helpers.ts";
import { statusProblem } from "../core/problem.ts";
import { storeOf } from "./store.ts";

/**
 * The parts of a Chat SDK `Chat` the inbox helpers use. `webhooks` and
 * `getAdapter` live on `Chat`, not on `ChatInstance`.
 */
export interface ChatLike extends Pick<ChatInstance, "getState"> {
  readonly webhooks: Readonly<
    Record<
      string,
      (request: Request, options?: WebhookOptions) => Promise<Response>
    >
  >;
  getAdapter(name: string): Adapter | undefined;
}

const APP: CredentialSubject = { type: "app" };

export interface ChannelAdapterOptions<A> {
  readonly credentials: CredentialProvider;
  /** The install's `credential_ref`, from `installations.get`. */
  readonly ref: CredentialRef;
  readonly subject?: CredentialSubject;
  /**
   * Builds the platform adapter. Pass `resolve` where the adapter takes a token
   * function (`createSlackAdapter({ botToken: resolve })`), so a token Vercel
   * Connect rotates is read per call; `token` is the one read up front.
   */
  readonly create: (
    token: CredentialToken,
    resolve: () => Promise<string>,
  ) => A | Promise<A>;
}

/**
 * A platform adapter built from the token the credential provider holds, so no
 * secret sits in env. The first read fails fast when the install has no
 * credential; `resolve` reads it again for each call the adapter makes.
 */
export async function channelAdapter<A>(
  options: ChannelAdapterOptions<A>,
): Promise<A> {
  const read = (): Promise<CredentialToken> =>
    options.credentials
      .getToken(options.ref, { subject: options.subject ?? APP })
      .orThrow();

  const token = await read();

  return options.create(token, async () => (await read()).token);
}

export interface InboxWebhookOptions {
  /**
   * `createInbox` on a service transport: the event lands in `inbound_events`
   * and `inboundHandler(...).drain()` replays it. Pass `sink` instead to keep
   * events somewhere else.
   */
  readonly inbox?: Inbox;
  /**
   * A durable sink such as the queue block's `createWebhookInbox`. The raw
   * request is stored as a `ChatWebhookPayload`; a worker replays it with
   * `handler.process(chatEventOf(message))`.
   */
  readonly sink?: ChatWebhookSink;
  /** The adapter name the event is replayed into later. */
  readonly adapter: string;
  readonly inboxId?: string;
  readonly tenant?: string;
  /**
   * With `ref`, checks the request with `credentials.verifyInbound` before
   * storing it.
   */
  readonly credentials?: CredentialProvider;
  readonly ref?: CredentialRef;
  /**
   * Checks the request when no credential ref does. Without either, every
   * request is stored.
   */
  readonly verify?: (
    request: Request,
    body: string,
  ) => boolean | Promise<boolean>;
  /**
   * The platform's event id, so a retried delivery is stored once. Without one,
   * every request is stored as a new event.
   */
  readonly externalId?: (
    body: string,
    request: Request,
  ) => string | undefined | PromiseLike<string | undefined>;
  /**
   * Requests the platform answers synchronously, such as Meta's `GET`
   * verification or Slack's `url_verification`. They go straight to this
   * handler instead of the store. Defaults to `GET` requests and Slack
   * challenges, handed to `passthroughHandler`.
   */
  readonly passthrough?: (request: Request, body: string) => boolean;
  readonly passthroughHandler?: (request: Request) => Promise<Response>;
  /** Runs after the event is stored, e.g. `after(() => handler.drain())`. */
  readonly after?: (stored: {
    readonly id: string;
    readonly duplicate: boolean;
  }) => void;
}

const DROPPED_HEADERS = new Set(["cookie", "authorization", "x-forwarded-for"]);

type Stored = { readonly id: string; readonly duplicate: boolean } | null;

async function storeInInbox(
  inbox: Inbox | undefined,
  event: Parameters<Inbox["inbound"]["store"]>[0],
): Promise<Stored> {
  if (inbox === undefined) {
    return null;
  }

  const stored = await inbox.inbound.store(event);

  return stored.ok ? stored.data : null;
}

/** Reads what a sink's `store` answers: a value, or a block's `Result`. */
async function storeInSink(
  sink: ChatWebhookSink,
  event: Parameters<ChatWebhookSink["store"]>[0],
): Promise<Stored> {
  let outcome: unknown;

  try {
    outcome = await sink.store(event);
  } catch {
    return null;
  }

  if (isRecord(outcome) && outcome["ok"] === false) {
    return null;
  }

  const data =
    isRecord(outcome) && "data" in outcome ? outcome["data"] : outcome;

  return {
    id:
      isRecord(data) && data["id"] !== undefined
        ? String(data["id"])
        : event.id,
    duplicate: isRecord(data) && data["duplicate"] === true,
  };
}

const defaultPassthrough = (request: Request, body: string): boolean =>
  request.method === "GET" || body.includes('"type":"url_verification"');

const UNVERIFIED = "The request's signature or token is not accepted.";

/**
 * A route handler that verifies a channel webhook, stores the raw event in the
 * inbox's `inbound_events` and answers 200 at once. `inboundHandler` replays it
 * into Chat SDK later, so a slow bot never makes the platform retry.
 */
export function webhook(
  options: InboxWebhookOptions,
): (request: Request) => Promise<Response> {
  if (options.inbox === undefined && options.sink === undefined) {
    throw new TypeError("webhook needs an `inbox` or a `sink`");
  }

  const passthrough = options.passthrough ?? defaultPassthrough;

  return async (request) => {
    const body = await request.clone().text();

    if (passthrough(request, body)) {
      return options.passthroughHandler
        ? options.passthroughHandler(request)
        : statusProblem(404);
    }

    if (options.ref) {
      const provider = options.credentials;

      if (!provider?.verifyInbound) {
        return statusProblem(500, {
          detail: "The credential provider can't verify inbound requests.",
        });
      }

      const verified = await provider.verifyInbound(request, options.ref);

      if (!verified.ok || !verified.data) {
        return statusProblem(401, { detail: UNVERIFIED });
      }
    } else if (options.verify && !(await options.verify(request, body))) {
      return statusProblem(401, { detail: UNVERIFIED });
    }

    const headers: Record<string, string> = {};

    for (const [key, value] of request.headers.entries()) {
      if (!DROPPED_HEADERS.has(key)) {
        headers[key] = value;
      }
    }

    const externalId = await options.externalId?.(body, request);

    const stored = options.sink
      ? await storeInSink(options.sink, {
          id: externalId ?? crypto.randomUUID(),
          payload: {
            adapter: options.adapter,
            body,
            headers,
            ...(options.inboxId === undefined
              ? {}
              : { inboxId: options.inboxId }),
          },
          headers,
          ...(options.tenant === undefined ? {} : { tenant: options.tenant }),
        })
      : await storeInInbox(options.inbox, {
          adapter: options.adapter,
          body,
          headers,
          ...(externalId === undefined ? {} : { externalId }),
          ...(options.inboxId === undefined
            ? {}
            : { inboxId: options.inboxId }),
          ...(options.tenant === undefined ? {} : { tenant: options.tenant }),
        });

    if (stored === null) {
      return statusProblem(503, { detail: "The event was not stored." });
    }

    options.after?.(stored);

    return new Response("ok", { status: 200 });
  };
}

export interface MaintainOptions {
  /**
   * `createInbox` on a service transport, or a `ChatInboundStore` with
   * `maintain` (without it, only the state and the replay run).
   */
  readonly inbox: Inbox | ChatInboundStore;
  /** Replays events a crashed request left pending. */
  readonly handler?: InboundHandler;
  /**
   * `createSupabaseState(...)`: deletes expired locks, cache rows, lists and
   * queues.
   */
  readonly state?: {
    purge(options?: { readonly batch?: number }): Promise<number>;
  };
  /** How long processed webhook events stay. Defaults to 7 days. */
  readonly keepEvents?: number | string;
}

export interface MaintainResult {
  readonly woken: number;
  /** Scheduled replies sent. */
  readonly published: number;
  readonly purgedEvents: number;
  readonly replayed: DrainResult;
  readonly purgedState: number;
}

/**
 * The inbox's periodic work: wake snoozed conversations, send the scheduled
 * replies whose time came, replay and purge webhook events and sweep state. Run
 * it from a cron job.
 */
export async function maintain(
  options: MaintainOptions,
): Promise<MaintainResult> {
  const store = storeOf(options.inbox);

  const own = (await store.maintain?.({
    ...(options.keepEvents === undefined
      ? {}
      : { keepEvents: options.keepEvents }),
  })) ?? { woken: 0, published: 0, purgedEvents: 0 };

  const replayed = options.handler
    ? await options.handler.drain()
    : { processed: 0, failed: 0 };

  const purgedState = options.state ? await options.state.purge() : 0;

  return { ...own, replayed, purgedState };
}
