import type { StateAdapter } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";

import { isRecord } from "../core/block-helpers.ts";
import { PREFIX } from "./inbox-adapter-helpers.ts";

/** The key-value methods of a Chat SDK `StateAdapter` a stop request is kept in. */
export type TurnStopState = Pick<StateAdapter, "get" | "set" | "delete">;

/**
 * A stop that arrived before the turn could hear it. It names the turn it is
 * for, so a later turn of the same conversation is never stopped by it.
 */
export interface TurnStopRequest {
  /** The engine run the stop is for, such as a Workflow SDK run id. */
  readonly runId?: string;
  /** The stream that held the conversation when the stop arrived. */
  readonly streamId?: string;
  readonly reason?: string;
}

/** What resuming the stop hook of a thread's run came to. */
export interface TurnStopResume {
  readonly runId: string;
  /** `false` when the run has not created its stop hook yet. */
  readonly resumed: boolean;
}

export interface InboxTurnStopOptions {
  /** `createInbox` on a service transport. */
  readonly inbox: Inbox;
  /**
   * Where a stop waits for a turn that has not claimed the conversation yet:
   * the bot's state, such as `createSupabaseState(...)`. Give `inboxTurnStore`
   * the same state as `stops`.
   */
  readonly state: TurnStopState;
  /**
   * Resumes the stop hook of the thread's run with `payload`, and resolves to
   * `undefined` when the thread has no run: `(threadId, payload) =>
   * resumeThreadHook(threadId, payload, { tenant, token: durableStopToken })`
   * with `better-supabase/workflow-sdk` and `better-supabase/ai-sdk/workflow`.
   */
  readonly resume: (
    threadId: string,
    payload: { readonly reason?: string },
  ) => Promise<TurnStopResume | undefined>;
  /** Why the turn stops, as the stop hook's payload. Defaults to `stopped`. */
  readonly reason?: string;
  /**
   * Milliseconds a stop waits for its turn to claim the conversation. Defaults
   * to 600 000.
   */
  readonly ttlMs?: number;
}

export type InboxTurnStopResult =
  /** The run heard the stop on its hook. */
  | { readonly outcome: "stopped"; readonly runId: string }
  /** The stop waits for the turn's claim, which then ends without a pass. */
  | ({ readonly outcome: "requested" } & TurnStopRequest)
  /** No run and no stream: there was nothing to stop. */
  | { readonly outcome: "idle" };

/** Milliseconds a recorded stop waits for its turn by default. */
export const TURN_STOP_TTL_MS = 600_000;

/** The conversation of an inbox thread id, or the id itself. */
export function conversationOfThread(threadId: string): string {
  return threadId.startsWith(PREFIX)
    ? threadId.slice(threadId.lastIndexOf(":") + 1)
    : threadId;
}

/** The state key of a conversation's waiting stop. */
export function turnStopKey(threadId: string): string {
  return `bsb:turn-stop:${conversationOfThread(threadId)}`;
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/** The waiting stop of a thread, or `undefined` when none waits. */
export async function readTurnStop(
  state: Pick<TurnStopState, "get">,
  threadId: string,
): Promise<TurnStopRequest | undefined> {
  const stored = await state.get(turnStopKey(threadId));

  if (!isRecord(stored)) {
    return undefined;
  }

  const runId = text(stored["runId"]);
  const streamId = text(stored["streamId"]);
  const reason = text(stored["reason"]);

  return {
    ...(runId === undefined ? {} : { runId }),
    ...(streamId === undefined ? {} : { streamId }),
    ...(reason === undefined ? {} : { reason }),
  };
}

/**
 * Stops the turn of an inbox thread, whether it streams, waits on an approval
 * or has not started its pass. Give the function it returns to `stopOnAction`
 * as `stop` and to `inboxAdapter` as `onStop`.
 *
 * It resumes the stop hook of the thread's run, which aborts a pass and ends a
 * wait on approvals. A run that has not created its hook yet, and a stream that
 * holds the conversation without a run, get the stop through the store: it is
 * kept in `state` under the run and the stream, and the claim of
 * `inboxTurnStore` answers `stopRequested`, so the turn ends without a pass.
 * With no run and no stream it does nothing, so a stop pressed on an old
 * message never stops the next turn.
 */
export function inboxTurnStop(
  options: InboxTurnStopOptions,
): (threadId: string) => Promise<InboxTurnStopResult> {
  const { inbox, state } = options;
  const payload = { reason: options.reason ?? "stopped" };

  return async (threadId) => {
    const first = await options.resume(threadId, payload);

    if (first?.resumed === true) {
      return { outcome: "stopped", runId: first.runId };
    }

    const conversation = await inbox.conversations
      .getConversation(conversationOfThread(threadId))
      .orThrow();

    const streamId = conversation.activeStreamId ?? undefined;

    if (first === undefined && streamId === undefined) {
      return { outcome: "idle" };
    }

    const request: TurnStopRequest = {
      ...(first === undefined ? {} : { runId: first.runId }),
      ...(streamId === undefined ? {} : { streamId }),
      reason: payload.reason,
    };

    await state.set(
      turnStopKey(threadId),
      request,
      options.ttlMs ?? TURN_STOP_TTL_MS,
    );

    if (first === undefined) {
      return { outcome: "requested", ...request };
    }

    // The run may have created its hook and claimed the conversation between
    // the first try and the write above, and then it never reads the request.
    const second = await options.resume(threadId, payload);

    if (second?.resumed === true) {
      await state.delete(turnStopKey(threadId));

      return { outcome: "stopped", runId: second.runId };
    }

    return { outcome: "requested", ...request };
  };
}
