import type {
  Adapter,
  AdapterPostableMessage,
  Attachment,
  ChatInstance,
  Message,
  RawMessage,
  WebhookOptions,
} from "chat";

import type { Inbox } from "../blocks/inbox/inbox.ts";
import type {
  Conversation,
  InboundResult,
  InboxFileSource,
  InboxMessage,
  PendingInboxFile,
} from "../blocks/inbox/types.ts";
import type { MessageFile } from "../blocks/messaging/messaging.ts";
import type {
  CredentialProvider,
  CredentialRef,
  CredentialSubject,
  CredentialToken,
} from "../credentials/provider.ts";
import type { DeliveryParser, ParsedDeliveries } from "./delivery.ts";
import type { ChatActionDecision } from "./identity.ts";
import type {
  ChatInteractiveAction,
  InteractiveParser,
} from "./interactive.ts";
import type { ChatScheduler } from "./scheduler.ts";
import type {
  ChatInboundEvent,
  ChatInboundStore,
  ChatWebhookSink,
} from "./store.ts";

import { errorText, isRecord } from "../core/block-helpers.ts";
import { statusProblem } from "../core/problem.ts";
import { nowInstant } from "../core/temporal.ts";
import { DELIVERY_PARSERS } from "./delivery.ts";
import { chatActionOf } from "./identity.ts";
import { INTERACTIVE_PARSERS } from "./interactive.ts";
import { isInboundStore, storeOf } from "./store.ts";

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
const ECHO_TTL_MS = 24 * 60 * 60 * 1000;

const echoKey = (adapter: string, id: string): string =>
  `better-supabase:inbox:echo:${adapter}:${id}`;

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
  /** The platform's event id, so a retried delivery is stored once. */
  readonly externalId?: (body: string, request: Request) => string | undefined;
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

    const externalId = options.externalId?.(body, request);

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

/** The thread a Chat SDK handler gets, as much as `mirror` needs. */
export interface MirrorThread {
  readonly id: string;
  readonly adapter: { readonly name: string };
}

export interface InboundHandlerOptions {
  readonly chat: ChatLike;
  /**
   * `createInbox` on a service transport, or a `ChatInboundStore`. `drain` and
   * `importFiles` read the inbox's webhook store and files, so they need the
   * `Inbox`; with a store, replay events through `process`.
   */
  readonly inbox: Inbox | ChatInboundStore;
  /** The inbox each adapter's threads land in, by adapter name. */
  readonly inboxes: Readonly<Record<string, string>>;
  /**
   * Delivery status parsers by adapter name. Defaults to WhatsApp, Messenger,
   * Instagram and Twilio.
   */
  readonly parsers?: Readonly<Record<string, DeliveryParser>>;
  /**
   * Copies a platform file into storage for the inbox. Without it a file is
   * kept only when it has a public URL; platform URLs often need the bot's
   * token, so copy them. Either way the inbox stores it as a pending attachment
   * that `importFiles` fetches.
   */
  readonly copyFile?: (
    file: Attachment,
    context: { readonly adapter: string; readonly threadId: string },
  ) => Promise<InboxFileSource | null>;
  /**
   * The URL replayed requests carry. Defaults to
   * `https://inbox.local/<adapter>`.
   */
  readonly baseUrl?: string;
  /**
   * Passed to each adapter's webhook as `propagateHandlerErrors`: a handler
   * that throws fails the event, so `drain` replays it. Defaults to `false`,
   * where Chat SDK logs the error and the event counts as processed.
   */
  readonly propagateHandlerErrors?: boolean;
  /**
   * Whether Chat SDK's duplicate check runs on a replay. Chat SDK remembers
   * each message id it handled, so a retry of an event whose handler threw
   * would be dropped as a duplicate and lost.
   *
   * - `"first-attempt"` (the default) checks on the first attempt and skips the
   *   check from the second, so a retry reaches the handlers.
   * - `"always"` always checks. Use it when the Chat instance that replays has
   *   its own state and no retry should reprocess a message.
   * - `"never"` never checks: use it when the store or the queue already dedupes,
   *   as `chatWebhookPipeline` does.
   *
   * The attempt comes from `ChatInboundEvent.attempt`.
   */
  readonly deduplicate?: "first-attempt" | "always" | "never";
  /**
   * Interactive reply parsers by adapter name. Defaults to WhatsApp's button
   * and list replies (`whatsappInteractiveOf`).
   */
  readonly interactive?: Readonly<Record<string, InteractiveParser>>;
  /**
   * `chatActions(...)`: decides whether the contact behind a button reply may
   * act. A reply it refuses never reaches `onAction`. Without it every reply
   * reaches `onAction`, undecided.
   */
  readonly actions?: (
    action: ReturnType<typeof chatActionOf>,
  ) => Promise<ChatActionDecision>;
  /**
   * Runs for each button, list or quick reply in a replayed event. An event of
   * nothing but replies is not replayed into Chat SDK afterwards; one with
   * messages as well is. Without it replies reach Chat SDK like any message. A
   * throw fails the event, so it retries.
   */
  readonly onAction?: (
    action: ChatInteractiveAction,
    context: {
      readonly adapter: string;
      readonly event: ChatInboundEvent;
      /** The decision of `actions`; `undefined` without it. */
      readonly decision?: ChatActionDecision;
    },
  ) => Promise<void> | void;
}

export interface DrainResult {
  readonly processed: number;
  readonly failed: number;
}

export interface InboundHandler {
  /**
   * Replays one stored event: delivery statuses go to the inbox, the rest into
   * Chat SDK.
   */
  process(event: ChatInboundEvent): Promise<void>;
  /** Processes pending events, oldest first. */
  drain(options?: {
    readonly limit?: number;
    readonly maxAttempts?: number;
  }): Promise<DrainResult>;
  /**
   * Records a channel message in the inbox, from a Chat SDK handler. Skips the
   * bot's own messages (`author.isMe`) and the ones `deliver` posted (their
   * echo), returning `null` for those; other bots' messages are recorded.
   */
  mirror(thread: MirrorThread, message: Message): Promise<InboundResult | null>;
  /**
   * Fetches the channel files the inbox holds as pending attachments, writes
   * each to Storage and confirms it; a file that fails is marked `failed`.
   */
  importFiles(options: ImportFilesOptions): Promise<DrainResult>;
}

export interface ImportFilesOptions {
  /**
   * Writes the bytes to `file.bucket` at `file.path`, such as
   * `supabase.storage.from(file.bucket).upload(file.path, data)` with the
   * service role.
   */
  readonly write: (file: PendingInboxFile, data: Blob) => Promise<void>;
  /**
   * Reads a file. Defaults to fetching `file.source.url`; a source with only a
   * `path` (in `file.source.bucket`) fails until you pass `read`.
   */
  readonly read?: (file: PendingInboxFile) => Promise<Blob>;
  /** Defaults to 50. */
  readonly limit?: number;
}

async function getSource(file: PendingInboxFile): Promise<Blob> {
  if (file.source.url === undefined) {
    throw new Error(`file ${file.id} has no URL; pass read`);
  }

  const response = await fetch(file.source.url);

  if (!response.ok) {
    throw new Error(`${file.source.url} answered ${String(response.status)}`);
  }

  return response.blob();
}

/**
 * Replays stored webhook events and mirrors channel messages into the inbox. A
 * replay runs the adapter's own request check again, so an adapter that rejects
 * old signatures (Slack's five-minute window, or a Vercel Connect
 * `webhookVerifier`) fails events older than its window: drain them within it,
 * or let `webhook` verify and give the adapter a check that accepts replays.
 */
export function inboundHandler(options: InboundHandlerOptions): InboundHandler {
  const { chat } = options;
  const store = storeOf(options.inbox);
  // The webhook store and the file queue exist on the Inbox only.
  const inbox = isInboundStore(options.inbox) ? undefined : options.inbox;
  const parsers = options.parsers ?? DELIVERY_PARSERS;
  const baseUrl = options.baseUrl ?? "https://inbox.local";
  const interactiveParsers = options.interactive ?? INTERACTIVE_PARSERS;
  const dedupe = options.deduplicate ?? "first-attempt";

  const applyDeliveries = async (
    adapter: string,
    parsed: ParsedDeliveries,
  ): Promise<void> => {
    for (const update of parsed.updates) {
      await store.updateDeliveryStatus({
        channel: channelFor(adapter),
        externalId: update.externalId,
        status: update.status,
        ...(update.error === undefined ? {} : { error: update.error }),
      });
    }
  };

  const mark = async (
    event: ChatInboundEvent,
    status: "processing" | "processed" | "ignored" | "failed",
    error?: string,
  ): Promise<void> => {
    if (inbox === undefined) {
      return;
    }

    await inbox.inbound
      .setStatus({
        id: event.id,
        status,
        ...(error === undefined ? {} : { error }),
      })
      .orThrow();
  };

  const deduplicates = (event: ChatInboundEvent): boolean => {
    switch (dedupe) {
      case "always": {
        return true;
      }

      case "never": {
        return false;
      }

      case "first-attempt": {
        return (event.attempt ?? 1) <= 1;
      }

      default: {
        const unreachable: never = dedupe;

        return unreachable;
      }
    }
  };

  // Returns true when the event held nothing but replies.
  const applyActions = async (event: ChatInboundEvent): Promise<boolean> => {
    if (options.onAction === undefined) {
      return false;
    }

    const parsed = interactiveParsers[event.adapter]?.(event) ?? null;

    if (parsed === null || parsed.actions.length === 0) {
      return false;
    }

    for (const action of parsed.actions) {
      const decision = options.actions
        ? await options.actions(
            chatActionOf({
              actionId: action.actionId,
              ...(action.title === undefined ? {} : { value: action.title }),
              user: { userId: action.from },
              adapter: { name: event.adapter },
            }),
          )
        : undefined;

      if (decision !== undefined && !decision.allowed) {
        continue;
      }

      await options.onAction(action, {
        adapter: event.adapter,
        event,
        ...(decision === undefined ? {} : { decision }),
      });
    }

    return parsed.only;
  };

  const process = async (event: ChatInboundEvent): Promise<void> => {
    await mark(event, "processing");

    try {
      const parsed = parsers[event.adapter]?.(event) ?? null;

      if (parsed) {
        await applyDeliveries(event.adapter, parsed);
      }

      if (parsed?.only) {
        await mark(event, "processed");

        return;
      }

      if (await applyActions(event)) {
        await mark(event, "processed");

        return;
      }

      const handle = chat.webhooks[event.adapter];

      if (!handle) {
        await mark(event, "ignored", `no adapter named ${event.adapter}`);

        return;
      }

      const tasks: Promise<unknown>[] = [];

      const response = await handle(
        new Request(`${baseUrl}/${encodeURIComponent(event.adapter)}`, {
          method: "POST",
          headers: event.headers,
          body: event.body,
        }),
        {
          waitUntil: (task) => void tasks.push(task),
          ...(options.propagateHandlerErrors === true
            ? { propagateHandlerErrors: true }
            : {}),
          ...(deduplicates(event) ? {} : { deduplicate: false }),
        },
      );

      await Promise.all(tasks);

      if (response.status >= 400) {
        throw new Error(`${event.adapter} answered ${String(response.status)}`);
      }

      await mark(event, "processed");
    } catch (error) {
      await mark(event, "failed", errorText(error)).catch(() => undefined);
      throw error;
    }
  };

  const files = async (
    message: Message,
    adapter: string,
    threadId: string,
  ): Promise<InboxFileSource[]> => {
    const out: InboxFileSource[] = [];

    for (const file of message.attachments) {
      if (options.copyFile) {
        const copied = await options.copyFile(file, { adapter, threadId });

        if (copied) {
          out.push(copied);
        }
      } else if (file.url !== undefined) {
        out.push({
          url: file.url,
          ...(file.name === undefined ? {} : { name: file.name }),
          ...(file.mimeType === undefined
            ? {}
            : { contentType: file.mimeType }),
          ...(file.size === undefined ? {} : { size: file.size }),
        });
      }
    }

    return out;
  };

  return {
    process,
    drain: async (drainOptions = {}) => {
      if (inbox === undefined) {
        throw new TypeError(
          "drain reads the Inbox's webhook store: pass the Inbox, or replay events with process()",
        );
      }

      const events = await inbox.inbound
        .pending({
          limit: drainOptions.limit ?? 50,
          ...(drainOptions.maxAttempts === undefined
            ? {}
            : { maxAttempts: drainOptions.maxAttempts }),
        })
        .orThrow();

      let processed = 0;
      let failed = 0;

      for (const event of events) {
        try {
          await process({ ...event, attempt: event.attempts + 1 });
          processed += 1;
        } catch {
          failed += 1;
        }
      }

      return { processed, failed };
    },
    mirror: async (thread, message) => {
      const adapter = thread.adapter.name;

      if (message.author.isMe) {
        return null;
      }

      const state = chat.getState();

      if ((await state.get(echoKey(adapter, message.id))) !== null) {
        return null;
      }

      const inboxId = options.inboxes[adapter];

      if (inboxId === undefined) {
        throw new Error(`inboundHandler: no inbox for adapter "${adapter}"`);
      }

      const sources = await files(message, adapter, thread.id);

      return store.recordInbound({
        inboxId,
        threadId: thread.id,
        contact: {
          externalId: message.author.userId,
          name: message.author.fullName || message.author.userName,
          ...(message.author.email === undefined
            ? {}
            : { email: message.author.email }),
        },
        message: {
          body: message.text,
          externalId: message.id,
          ...(sources.length > 0 ? { files: sources } : {}),
        },
      });
    },
    importFiles: async (importOptions) => {
      if (inbox === undefined) {
        throw new TypeError("importFiles needs the Inbox, not a store");
      }

      const read = importOptions.read ?? getSource;

      const pending = await inbox.files
        .pending(importOptions.limit ?? 50)
        .orThrow();

      let processed = 0;
      let failed = 0;

      for (const file of pending) {
        try {
          await importOptions.write(file, await read(file));
          await inbox.files.stored(file.id).orThrow();
          processed += 1;
        } catch (error) {
          await inbox.files.failed({
            attachmentId: file.id,
            detail: errorText(error),
          });
          failed += 1;
        }
      }

      return { processed, failed };
    },
  };
}

const fromText = (message: InboxMessage): AdapterPostableMessage =>
  message.format === "markdown" ? { markdown: message.body } : message.body;

const CHANNELS: Readonly<Record<string, string>> = { twilio: "sms" };
const channelFor = (adapter: string): string => CHANNELS[adapter] ?? adapter;

/** The job the `inbox` module queues for a staff reply on a channel inbox. */
export interface InboxOutboundJob {
  readonly message_id: string;
  readonly conversation_id: string;
  readonly inbox_id?: string;
}

/** A file `deliver` posts next to a reply, in the Chat SDK's `FileUpload` shape. */
export interface DeliverFile {
  readonly data: Buffer | Blob | ArrayBuffer;
  readonly filename: string;
  readonly mimeType?: string;
}

export interface DeliverOptions {
  readonly chat: ChatLike;
  /** `createInbox` on a service transport, or a `ChatInboundStore`. */
  readonly inbox: Inbox | ChatInboundStore;
  /**
   * Reads an attachment of the staff reply (for example from Supabase Storage)
   * so it posts as a file. Without it a reply's attachments are not sent.
   * Return `null` to skip one.
   */
  readonly download?: (file: MessageFile) => Promise<DeliverFile | null>;
  /**
   * The adapter that posts a conversation's replies. Defaults to the inbox's
   * channel (`sms` posts with `twilio`).
   */
  readonly adapterFor?: (conversation: Conversation) => string;
  /**
   * The approved template to send when the channel's reply window is closed,
   * such as WhatsApp's 24 hours after the contact's last message. Return `null`
   * to post the message as is.
   */
  readonly template?: (context: {
    readonly conversation: Conversation;
    readonly message: InboxMessage;
    readonly adapter: Adapter;
  }) => Promise<AdapterPostableMessage | null> | AdapterPostableMessage | null;
  /**
   * How often a post the platform rate-limits is retried in place, after the
   * `retryAfterMs` (or `retryAfter` seconds) the error carries. Defaults to 2.
   */
  readonly rateLimitRetries?: number;
  /**
   * The longest wait a retry takes; a longer `retryAfter` throws so the job
   * retries later. Defaults to 10 seconds.
   */
  readonly maxRetryWaitMs?: number;
}

/**
 * The wait a Chat SDK rate limit error asks for: `RateLimitError`'s
 * `retryAfterMs`, or the `retryAfter` seconds of `@chat-adapter/shared`'s
 * `AdapterRateLimitError`. `undefined` for any other error.
 */
function rateLimitWaitMs(error: unknown): number | undefined {
  if (
    typeof error !== "object" ||
    error === null ||
    !("code" in error) ||
    error.code !== "RATE_LIMITED"
  ) {
    return undefined;
  }

  if ("retryAfterMs" in error && typeof error.retryAfterMs === "number") {
    return error.retryAfterMs;
  }

  if ("retryAfter" in error && typeof error.retryAfter === "number") {
    return error.retryAfter * 1000;
  }

  return 0;
}

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

/**
 * True while WhatsApp's customer service window is open: within 24 hours of the
 * contact's last message.
 */
export async function whatsappWindowOpen(
  inbox: Inbox | ChatInboundStore,
  conversationId: string,
  now: Temporal.Instant = nowInstant(),
): Promise<boolean> {
  const last = await storeOf(inbox).lastInboundAt(conversationId);

  return (
    last !== null &&
    last.add({ hours: 24 }).epochMilliseconds > now.epochMilliseconds
  );
}

/**
 * Posts a staff reply the `inbox` module queued on its channel, records the
 * delivery with the platform's message id, and remembers the id so `mirror`
 * skips the platform's echo. A rate-limited post waits and retries in place
 * (`rateLimitRetries`); a failed post is recorded and thrown, so the job
 * retries.
 */
export function deliver(
  options: DeliverOptions,
): (job: InboxOutboundJob) => Promise<RawMessage | null> {
  const { chat } = options;
  const store = storeOf(options.inbox);
  const retries = options.rateLimitRetries ?? 2;
  const maxWait = options.maxRetryWaitMs ?? 10_000;

  const postWithRetry = async (
    post: () => Promise<RawMessage>,
  ): Promise<RawMessage> => {
    for (let attempt = 0; ; attempt += 1) {
      try {
        return await post();
      } catch (error) {
        const wait = rateLimitWaitMs(error);

        if (wait === undefined || attempt >= retries || wait > maxWait) {
          throw error;
        }

        await sleep(wait);
      }
    }
  };

  return async (job) => {
    const found = await store.outbound(job.message_id);

    if (!found) {
      return null;
    }

    const { message, conversation } = found;

    const name =
      options.adapterFor?.(conversation) ??
      (conversation.inbox?.channel === "sms"
        ? "twilio"
        : conversation.inbox?.channel);

    const adapter = name === undefined ? undefined : chat.getAdapter(name);

    if (!adapter || name === undefined) {
      throw new Error(
        `deliver: no adapter for conversation ${conversation.id}`,
      );
    }

    const channel = conversation.inbox?.channel ?? name;

    try {
      const template = await options.template?.({
        conversation,
        message,
        adapter,
      });

      const files: DeliverFile[] = [];

      for (const attachment of template ? [] : message.attachments) {
        const file = await options.download?.(attachment);

        if (file) {
          files.push(file);
        }
      }

      const text =
        message.format === "markdown"
          ? { markdown: message.body }
          : { raw: message.body };

      const content =
        template ?? (files.length > 0 ? { ...text, files } : fromText(message));

      const raw = await postWithRetry(() =>
        adapter.postMessage(conversation.threadId, content),
      );

      await chat.getState().set(echoKey(name, raw.id), true, ECHO_TTL_MS);
      await store.recordOutbound({
        messageId: message.id,
        channel,
        externalId: raw.id,
      });

      return raw;
    } catch (error) {
      await store
        .recordDeliveryAttempt({
          messageId: message.id,
          channel,
          status: "failed",
          error: errorText(error),
        })
        .catch(() => undefined);
      throw error;
    }
  };
}

export interface MaintainOptions {
  /**
   * `createInbox` on a service transport, or a `ChatInboundStore` with
   * `maintain` (without it, only the state, the replay and the scheduled posts
   * run).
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
  /** Posts the bot's scheduled messages that are due (`stateScheduler`). */
  readonly scheduled?: {
    readonly chat: Pick<ChatLike, "getAdapter">;
    readonly scheduler: ChatScheduler;
  };
}

export interface MaintainResult {
  readonly woken: number;
  /** Scheduled replies sent. */
  readonly published: number;
  readonly purgedEvents: number;
  readonly replayed: DrainResult;
  readonly purgedState: number;
  /** The bot's scheduled messages sent. */
  readonly posted: number;
}

/**
 * The inbox's periodic work: wake snoozed conversations, send the scheduled
 * replies whose time came, replay and purge webhook events, sweep state and
 * post the bot's due scheduled messages. Run it from a cron job.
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

  const posted = options.scheduled
    ? (await options.scheduled.scheduler.publishDue(options.scheduled.chat))
        .published
    : 0;

  return { ...own, replayed, purgedState, posted };
}
