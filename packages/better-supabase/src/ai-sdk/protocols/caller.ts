import type { UIMessageChunk } from "ai";

import type { AuthSession } from "../../auth/view.ts";
import type { AssistantContext } from "../chat/assistant-types.ts";

import { getBodyCapped } from "../../core/block-helpers.ts";
import { methodNotAllowed, statusProblem } from "../../core/problem.ts";
import { assistantActorOf } from "../chat/continuation.ts";

/** The caller of one request, as the app's own auth read it. */
export interface ProtocolCaller {
  /**
   * The verified session: `toSession(auth)` of `betterSupabase`, or the API key
   * session of the `api-keys` block. Never build it from the request body.
   */
  readonly session: AuthSession;
  /**
   * The chat block under that caller. The user and, for a key bound to one, the
   * organization of `session` win over the ones here.
   */
  readonly context: AssistantContext;
}

/** The options both protocol endpoints take. */
export interface ProtocolHandlerOptions<Caller extends ProtocolCaller> {
  /**
   * Reads the caller from the request's credentials. `undefined` and a session
   * without credentials answer 401; return a `Response` to refuse in another
   * way, such as the 429 of a rate limit.
   */
  readonly resolve: (
    request: Request,
  ) => Promise<Caller | Response | undefined> | Caller | Response | undefined;
  /** The largest request body in bytes; a larger one answers 413. Default 4 MiB. */
  readonly maxBodyBytes?: number;
}

const MAX_BODY_BYTES = 4_194_304;

/** A caller with a session, and the context its answers run under. */
export interface Admitted<Caller> {
  readonly caller: Caller;
  readonly context: AssistantContext;
  readonly body: unknown;
}

/**
 * The checks before a protocol reads its body: method, credentials, media type
 * and size. The user, the tenant and who acts come from the session.
 */
export async function admit<Caller extends ProtocolCaller>(
  request: Request,
  options: ProtocolHandlerOptions<Caller>,
): Promise<Admitted<Caller> | Response> {
  if (request.method !== "POST") {
    return methodNotAllowed(["POST"]);
  }

  const caller = await options.resolve(request);

  if (caller instanceof Response) {
    return caller;
  }

  const context = caller && contextOf(caller);

  if (caller === undefined || context === undefined) {
    return statusProblem(401, { detail: "Send valid credentials." });
  }

  const type = request.headers.get("content-type") ?? "";

  if (type.split(";")[0]?.trim().toLowerCase() !== "application/json") {
    return statusProblem(415, { detail: "Send an application/json body." });
  }

  const text = await getBodyCapped(
    request,
    options.maxBodyBytes ?? MAX_BODY_BYTES,
  );

  if (text === undefined) {
    return statusProblem(413, { detail: "The request body is too large." });
  }

  try {
    const body: unknown = JSON.parse(text);

    return { caller, context, body };
  } catch {
    return statusProblem(400, { detail: "The body is not valid JSON." });
  }
}

function contextOf({
  session,
  context,
}: ProtocolCaller): AssistantContext | undefined {
  if (session.kind === "none" || session.kind === "invalid") {
    return undefined;
  }

  const { actor: _actor, ...rest } = context;
  const actor = assistantActorOf(session);
  const user = session.kind === "user" ? session.user.id : undefined;
  const key = session.kind === "apiKey" ? session : undefined;

  return {
    ...rest,
    userId: user ?? key?.userId ?? context.userId,
    organizationId: key?.organizationId ?? context.organizationId,
    ...(actor === undefined ? {} : { actor }),
  };
}

/**
 * Reads a stream, and cancels it when the loop stops early.
 *
 * @yields {UIMessageChunk} Each chunk
 */
export async function* chunksOf(
  stream: ReadableStream<UIMessageChunk>,
): AsyncGenerator<UIMessageChunk, void> {
  const reader = stream.getReader();
  let ended = false;

  try {
    for (;;) {
      const { done, value } = await reader.read();

      if (done) {
        ended = true;

        return;
      }

      yield value;
    }
  } finally {
    if (!ended) {
      // Not awaited: a tee branch settles its cancel with the stored one.
      void reader.cancel().catch(() => undefined);
    }
  }
}

/**
 * Protocol events as a `text/event-stream` body. `abort` fires when the client
 * leaves, which stops the run.
 */
export function eventStream<Event>(
  events: AsyncGenerator<Event, void>,
  encode: (event: Event) => string,
  abort: AbortController,
): Response {
  const encoder = new TextEncoder();

  const body = new ReadableStream<Uint8Array<ArrayBuffer>>({
    async pull(controller) {
      const { done, value } = await events.next();

      if (done === true) {
        controller.close();

        return;
      }

      controller.enqueue(encoder.encode(encode(value)));
    },
    cancel(reason) {
      abort.abort(reason);
      void events.return().catch(() => undefined);
    },
  });

  return new Response(body, {
    headers: {
      "cache-control": "no-cache, no-transform",
      "content-type": "text/event-stream; charset=utf-8",
      "x-accel-buffering": "no",
    },
  });
}

/** `value` as JSON text; a tool may return `undefined`, which JSON lacks. */
export const textOfJson = (value: unknown): string =>
  value === undefined ? "null" : JSON.stringify(value);

/** Aborts with the request, or when the event stream's reader leaves. */
export function abortWith(request: Request): AbortController {
  const abort = new AbortController();

  if (request.signal.aborted) {
    abort.abort(request.signal.reason);
  } else {
    request.signal.addEventListener(
      "abort",
      () => {
        abort.abort(request.signal.reason);
      },
      { once: true },
    );
  }

  return abort;
}
