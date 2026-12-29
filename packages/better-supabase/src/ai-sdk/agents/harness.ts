import type { AiChat } from "../../blocks/ai-chat/ai-chat.ts";
import type { AiHarnessSessions } from "../../blocks/ai-chat/durable.ts";
import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";

import { errorText, sha256Hex } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { problemResponse } from "../../core/problem.ts";
import { err, ok } from "../../core/result.ts";
import { afterResponse, badRequest, getJson } from "../http.ts";

/**
 * A durable `HarnessAgent` session: three ids that name it in any process. The
 * World holds its log and stream, so the route only stores the ids.
 */
export interface HarnessRouteSession {
  readonly sessionId: string;
  readonly sandboxId: string;
  readonly runId: string;
}

/** The part of a `StreamTextResult` the route reads. */
export interface HarnessRouteResult {
  toUIMessageStreamResponse(): Response;
  /** Settles when the turn ended, or rejects when it failed. */
  readonly finishReason: PromiseLike<unknown>;
}

/**
 * The part of a durable `HarnessAgent` (`@ai-sdk/harness` 2, a `HarnessV2`
 * adapter, `world` and `id` set) the route calls, so `@ai-sdk/harness` stays an
 * optional peer. A `HarnessAgent` satisfies it (`tests/ai-sdk/agents`).
 */
export interface HarnessRouteAgent<
  S extends HarnessRouteSession = HarnessRouteSession,
> {
  readonly id: string | undefined;
  readonly harnessId: string;
  isDurable(): boolean;
  createSession(options: {
    sessionId?: string;
    sandboxId?: string;
    runId?: string;
    abortSignal?: AbortSignal;
  }): PromiseLike<S>;
  stream(options: {
    session: S;
    prompt: string;
    abortSignal?: AbortSignal;
  }): PromiseLike<HarnessRouteResult>;
  readStream(options: {
    session: S;
    abortSignal?: AbortSignal;
  }): PromiseLike<HarnessRouteResult>;
  steer(options: {
    session: S;
    prompt: string;
  }): PromiseLike<{ readonly submissionId: string }>;
  cancel(options: {
    session: S;
  }): PromiseLike<{ readonly submissionId: string }>;
}

/**
 * Where a message sent during a turn is kept, so the chat's transcript has it.
 * The running turn gets the message from `agent.steer`, not from here.
 */
export interface SteeringLog {
  record(input: {
    chatId: string;
    messageId: string;
    text: string;
  }): Promise<Result<void>>;
}

/**
 * Keeps steering messages on the chat's own messages: a steering message is a
 * user message on the chat (`metadata.steering` is `true`), so it is in the
 * transcript, ordered, and readable only by the people who can read the chat.
 * Run it as the user (`createAiChat` with the user's transport).
 */
export function chatSteering(chat: Pick<AiChat, "messages">): SteeringLog {
  return {
    async record({ chatId, messageId, text }) {
      const stored = await chat.messages.appendUser({
        chatId,
        message: {
          id: messageId,
          role: "user",
          parts: [{ type: "text", text }],
          metadata: { steering: true },
        },
      });

      return stored.ok ? ok(undefined) : err(stored.error);
    },
  };
}

/** Who asks, for one harness request. */
export interface HarnessContext {
  readonly userId: string;
  readonly organizationId?: string;
  /** Keeps the function alive until the turn ends: `after` in Next.js. */
  readonly waitUntil?: (promise: Promise<unknown>) => void;
}

export interface HarnessRouteOptions<S extends HarnessRouteSession> {
  /** A durable agent: `new HarnessAgent({ id, world, harness, ... })`. */
  readonly agent: HarnessRouteAgent<S>;
  /**
   * The id of the chat's sandbox, stored on the session when it is created. The
   * agent's `getSandboxSession` resolves it in every drive, including the
   * background ones, so it must name the same sandbox each time: the sandbox
   * name `vercel.forChat` gives, for instance. Runs after `authorize` on every
   * turn, so it can also create or wake the sandbox.
   */
  readonly sandboxId: (
    context: HarnessContext,
    chatId: string,
  ) => string | PromiseLike<string>;
  readonly sessions: AiHarnessSessions;
  /**
   * Whether the caller may drive this chat; the access check. Return an error
   * (`forbidden`, `not_found`) to refuse. Run it as the user so the chat's
   * policies decide.
   */
  readonly authorize: (
    context: HarnessContext,
    chatId: string,
  ) => Promise<DbError | undefined>;
  /** Keeps steering messages in the transcript; omit to keep none. */
  readonly steering?: SteeringLog;
  /**
   * Seconds the chat's session stays locked to one turn when the turn's process
   * stops answering. Default 300.
   */
  readonly lockTtlSeconds?: number;
  /** Receives a failure to record a status or a steering message. */
  readonly onError?: (error: unknown) => void;
}

/** The routes of one durable harness agent's chats. */
export interface HarnessRoute {
  /** A turn: the body is `{ chatId, prompt }`; the answer is the UI stream. */
  respond(request: Request, context: HarnessContext): Promise<Response>;
  /**
   * Reattaches to the chat's running turn, for `useChat({ resume: true })`: the
   * UI stream of the turn, or 204 when no turn runs.
   */
  reconnect(
    request: Request,
    context: HarnessContext,
    chatId: string,
  ): Promise<Response>;
  /**
   * A message sent while a turn runs: the body is `{ chatId, messageId, text
   * }`. It reaches the running turn through `agent.steer`, from any instance;
   * the answer is 202, or 409 when no turn runs.
   */
  steer(request: Request, context: HarnessContext): Promise<Response>;
  /** Cancels the running turn: the body is `{ chatId }`; the answer is 202. */
  cancel(request: Request, context: HarnessContext): Promise<Response>;
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

const settle = async (value: PromiseLike<unknown>): Promise<void> => {
  try {
    await value;
  } catch {
    // The failure reaches the client through the stream.
  }
};

/** The ids the route stores in the session row's `resume_state`. */
interface StoredHandle extends HarnessRouteSession {
  readonly v: 2;
}

function handleOf(value: unknown): StoredHandle | undefined {
  if (
    !isRecord(value) ||
    value["v"] !== 2 ||
    typeof value["sessionId"] !== "string" ||
    typeof value["sandboxId"] !== "string" ||
    typeof value["runId"] !== "string"
  ) {
    return undefined;
  }

  return {
    v: 2,
    sessionId: value["sessionId"],
    sandboxId: value["sandboxId"],
    runId: value["runId"],
  };
}

const noTurn = (): Response =>
  problemResponse(
    dbError("conflict", "This chat has no turn in progress.", {
      hint: "Send the message as a new turn.",
    }),
  );

/**
 * The routes of a durable `HarnessAgent` chat. The agent's World holds every
 * session's log and stream, so a turn survives the request, the function and a
 * crash: a background drive picks it up. The session row of the `ai-chat` block
 * keeps only the session's ids, plain, since the World encrypts the session
 * itself (the Supabase World with its Vault key).
 *
 * `respond` checks access, takes the chat's session lock (a second turn gets
 * 409), creates the session on the first turn and restores it by its run after
 * that, and streams the turn as UI messages. Closing the request ends the
 * response, not the turn. `steer` and `cancel` reach the running turn from any
 * instance through the World.
 */
export function harnessRoute<S extends HarnessRouteSession>(
  options: HarnessRouteOptions<S>,
): HarnessRoute {
  const { agent, sessions } = options;

  if (!agent.isDurable() || agent.id === undefined) {
    throw new TypeError(
      "harnessRoute needs a durable HarnessAgent: pass `id` and a `world`, such as createSupabaseWorld() from better-supabase/workflow-sdk/world.",
    );
  }

  const { harnessId } = agent;
  const report = (error: unknown) => options.onError?.(error);

  /** The chat's stored session, restored by its run; `undefined` if none. */
  const restore = async (
    chatId: string,
  ): Promise<Result<{ session: S; status: string } | undefined>> => {
    const stored = await sessions.load({ chatId, harnessId });

    if (!stored.ok) {
      return err(stored.error);
    }

    const handle = handleOf(stored.data?.resumeState);

    if (stored.data === undefined || handle === undefined) {
      return ok(undefined);
    }

    try {
      const session = await agent.createSession({
        sessionId: handle.sessionId,
        sandboxId: handle.sandboxId,
        runId: handle.runId,
      });

      return ok({ session, status: stored.data.status });
    } catch (error) {
      return err(dbError("network", errorText(error)));
    }
  };

  const setStatus = async (
    chatId: string,
    holder: string,
    status: "active" | "idle",
  ): Promise<void> => {
    const saved = await sessions.upsert({
      chatId,
      harnessId,
      holder,
      patch: { status },
    });

    if (!saved.ok) {
      report(saved.error);
    }
  };

  /** Parses a JSON body and checks access; a `Response` when it refuses. */
  const admit = async <const F extends string>(
    request: Request,
    context: HarnessContext,
    fields: readonly F[],
  ): Promise<Record<F | "chatId", string> | Response> => {
    const body = await getJson(request);

    if (!isRecord(body)) {
      return badRequest("Expected a JSON object.");
    }

    const names = ["chatId", ...fields];
    const entries: [string, string][] = [];

    for (const field of names) {
      const value = text(body[field]);

      if (value === undefined) {
        return badRequest(`Expected ${names.join(", ")}.`);
      }

      entries.push([field, value]);
    }

    // SAFETY: the loop above read a string for every name in `names`.
    const values = Object.fromEntries(entries) as Record<F | "chatId", string>;
    const refused = await options.authorize(context, values.chatId);

    return refused ? problemResponse(refused) : values;
  };

  return {
    async respond(request, context) {
      const input = await admit(request, context, ["prompt"]);

      if (input instanceof Response) {
        return input;
      }

      const { chatId, prompt } = input;
      const holder = crypto.randomUUID();

      const locked = await sessions.lock({
        chatId,
        harnessId,
        holder,
        ...(options.lockTtlSeconds === undefined
          ? {}
          : { ttlSeconds: options.lockTtlSeconds }),
      });

      if (!locked.ok) {
        return problemResponse(locked.error);
      }

      if (!locked.data) {
        return problemResponse(
          dbError("conflict", "This chat has a turn in progress.", {
            hint: "Send the message as a steering message, or wait for the turn.",
          }),
        );
      }

      const release = async () => {
        await sessions.unlock({ chatId, harnessId, holder });
      };

      let session: S;
      let result: HarnessRouteResult;

      try {
        const restored = await restore(chatId);

        if (!restored.ok) {
          await release();

          return problemResponse(restored.error);
        }

        if (restored.data === undefined) {
          session = await agent.createSession({
            sessionId: await sha256Hex(`${chatId}:${harnessId}`),
            sandboxId: await options.sandboxId(context, chatId),
          });

          const handle: StoredHandle = {
            v: 2,
            sessionId: session.sessionId,
            sandboxId: session.sandboxId,
            runId: session.runId,
          };

          const saved = await sessions.upsert({
            chatId,
            harnessId,
            holder,
            patch: { resumeState: handle, status: "active" },
          });

          if (!saved.ok) {
            await release();

            return problemResponse(saved.error);
          }
        } else {
          session = restored.data.session;
          // Wakes the chat's sandbox; the stored id stays the session's.
          await options.sandboxId(context, chatId);
          await setStatus(chatId, holder, "active");
        }

        result = await agent.stream({
          session,
          prompt,
          abortSignal: request.signal,
        });
      } catch (error) {
        await release();

        return problemResponse(dbError("network", errorText(error)));
      }

      const finish = async () => {
        await settle(result.finishReason);

        try {
          await setStatus(chatId, holder, "idle");
        } finally {
          await release();
        }
      };

      afterResponse(context.waitUntil, finish(), report);

      return result.toUIMessageStreamResponse();
    },

    async reconnect(request, context, chatId) {
      const refused = await options.authorize(context, chatId);

      if (refused) {
        return problemResponse(refused);
      }

      const restored = await restore(chatId);

      if (!restored.ok) {
        return problemResponse(restored.error);
      }

      if (restored.data?.status !== "active") {
        return new Response(null, { status: 204 });
      }

      try {
        const result = await agent.readStream({
          session: restored.data.session,
          abortSignal: request.signal,
        });

        return result.toUIMessageStreamResponse();
      } catch (error) {
        return problemResponse(dbError("network", errorText(error)));
      }
    },

    async steer(request, context) {
      const input = await admit(request, context, ["messageId", "text"]);

      if (input instanceof Response) {
        return input;
      }

      const { chatId, text: message } = input;
      const restored = await restore(chatId);

      if (!restored.ok) {
        return problemResponse(restored.error);
      }

      if (restored.data === undefined) {
        return noTurn();
      }

      let submissionId: string;

      try {
        ({ submissionId } = await agent.steer({
          session: restored.data.session,
          prompt: message,
        }));
      } catch {
        // The harness rejects a steer when the session has no open turn.
        return noTurn();
      }

      const recorded = await options.steering?.record({
        chatId,
        messageId: input.messageId,
        text: message,
      });

      if (recorded?.ok === false) {
        report(recorded.error);
      }

      return Response.json({ submissionId }, { status: 202 });
    },

    async cancel(request, context) {
      const input = await admit(request, context, []);

      if (input instanceof Response) {
        return input;
      }

      const restored = await restore(input.chatId);

      if (!restored.ok) {
        return problemResponse(restored.error);
      }

      if (restored.data === undefined) {
        return noTurn();
      }

      try {
        const { submissionId } = await agent.cancel({
          session: restored.data.session,
        });

        return Response.json({ submissionId }, { status: 202 });
      } catch (error) {
        return problemResponse(dbError("network", errorText(error)));
      }
    },
  };
}
