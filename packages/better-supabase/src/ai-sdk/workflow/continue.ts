import { getRun, resumeHook } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type {
  AiChat,
  AiDisplacedRun,
  AiTurnContinuation,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiToolEventData } from "../../core/block-events.ts";
import type { TurnResume } from "./turn-blocks.ts";

import { DbException } from "../../core/db-exception.ts";
import { durableStopToken, durableTurnToken } from "./turn.ts";

/** The `engine` of a run the Workflow SDK executes. */
export const WORKFLOW_ENGINE = "workflow";

/**
 * Ends the workflow run a claim took the chat over from, so it writes nothing
 * more to the chat: the run is cancelled, or stopped through its hook when the
 * World refuses the cancel. `current` is the run being continued, which is
 * never ended. The database has already cancelled the displaced run's stream
 * and closed its `ai_runs` row.
 */
export async function endDisplaced(
  displaced: AiDisplacedRun | undefined,
  current?: string,
): Promise<void> {
  const workflowRunId = displaced?.externalRunId;

  if (
    displaced?.engine !== WORKFLOW_ENGINE ||
    workflowRunId === undefined ||
    workflowRunId === current
  ) {
    return;
  }

  try {
    await getRun(workflowRunId).cancel();
  } catch {
    await resumeHook(durableStopToken(workflowRunId), {}).catch(
      () => undefined,
    );
  }
}

export type ClaimedTurn = Extract<
  AiTurnContinuation,
  { readonly continued: true }
>;

/**
 * Resumes the waiting turn with the segment the database claimed for it.
 * `false` means the turn no longer waits: its claim is released. Any other
 * failure throws and leaves the claim, so the same call made again resumes the
 * turn or releases the claim.
 */
export async function resumeClaimed(
  chats: Pick<AiChat, "runs">,
  turn: ClaimedTurn,
): Promise<boolean> {
  await endDisplaced(turn.displaced, turn.externalRunId);

  const resume: TurnResume = { streamId: turn.streamId, runId: turn.runId };

  try {
    await resumeHook(durableTurnToken(turn.externalRunId), resume);
  } catch (cause) {
    if (!HookNotFoundError.is(cause)) {
      throw cause;
    }

    const released = await chats.runs.release({
      chatId: turn.chatId,
      streamId: turn.streamId,
      status: "failed",
      error: String(cause),
    });

    // The claimed segment would hold the chat until it goes stale, and the
    // same call made again releases it.
    if (!released.ok) {
      throw new DbException(released.error);
    }

    return false;
  }

  return true;
}

/** What `continueDurableTurn` did. */
export type DurableTurnContinued =
  | {
      readonly continued: true;
      /** The stream of the segment the turn writes next. */
      readonly streamId: string;
      readonly workflowRunId: string;
    }
  | {
      readonly continued: false;
      /**
       * Why not: approvals are `pending`, the run is `not_durable`, a later
       * segment already `continued` the turn, another stream holds the chat
       * (`busy`), or the turn is `not_waiting` any more.
       */
      readonly reason:
        | "pending"
        | "not_durable"
        | "continued"
        | "busy"
        | "not_waiting";
    };

/**
 * Continues the durable turn an approval belongs to, for a decision made
 * outside `durableChat`: by the approvals block, an inbox or SQL. Call it from
 * the handler of the `ai_tool_approval.decided` event with the chat block on
 * the service role. It claims the turn's next segment once none of its
 * approvals is pending and resumes the workflow. An event delivered twice
 * resumes the same segment, which the turn takes once. A database error or a
 * World that can't be reached throws, so the event is delivered again.
 */
export async function continueDurableTurn(
  chats: Pick<AiChat, "runs">,
  event: Pick<AiToolEventData, "approvalId">,
): Promise<DurableTurnContinued> {
  if (event.approvalId === undefined) {
    return { continued: false, reason: "not_durable" };
  }

  const turn = await chats.runs
    .continueTurn({ approvalId: event.approvalId })
    .orThrow();

  if (!turn.continued) {
    return { continued: false, reason: turn.reason };
  }

  return (await resumeClaimed(chats, turn))
    ? {
        continued: true,
        streamId: turn.streamId,
        workflowRunId: turn.externalRunId,
      }
    : { continued: false, reason: "not_waiting" };
}
