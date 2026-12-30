import type { ModelCallStreamPart } from "@ai-sdk/workflow";

import { FatalError, RetryableError } from "workflow";

import type { AiChat } from "../../blocks/ai-chat/ai-chat.ts";
import type {
  AiDataPart,
  AiMessage,
  AiReasoningPart,
  AiTextPart,
} from "../../blocks/ai-chat/message.ts";
import type { DbErrorKind } from "../../core/errors.ts";
import type { CostBackfillPayload } from "../cost-backfill.ts";
import type {
  TurnApprovalsInput,
  TurnClaim,
  TurnClaimInput,
  TurnDecision,
  TurnDecisionsInput,
  TurnExpireInput,
  TurnReleaseInput,
  TurnSaveInput,
  TurnStepInput,
  TurnStepName,
  TurnStepOutput,
  TurnStore,
  TurnStreamExtras,
} from "../turn-store.ts";

import { DbException } from "../../core/db-exception.ts";
import { dbError, isRaised } from "../../core/errors.ts";
import { AI_SDK_UI_FORMAT, toUIMessage } from "../messages.ts";
import { runTurnStep } from "../turn-store.ts";
import { runRelease } from "../usage.ts";
import {
  collectExtrasFromParts,
  collectStreamSnapshot,
  EMPTY_STREAM_EXTRAS,
} from "./stream-snapshot.ts";

export interface AiChatTurnStoreOptions {
  /**
   * Called with the cost backfill payload when the gateway hasn't reported a
   * cost yet.
   */
  readonly enqueueCostBackfill?: (
    payload: CostBackfillPayload,
  ) => Promise<unknown>;
}

function mergeExtras(message: AiMessage, extras: TurnStreamExtras): AiMessage {
  const unfinished: (AiTextPart | AiReasoningPart)[] = extras.unfinished.map(
    (part) => ({ type: part.type, text: part.text, state: "done" as const }),
  );

  const data: AiDataPart[] = extras.data.map((part) => ({
    type: "data",
    name: part.name,
    ...(part.id === undefined ? {} : { id: part.id }),
    data: part.data,
  }));

  const metadata = { ...message.metadata, ...extras.metadata };

  return {
    ...message,
    parts: [...message.parts, ...unfinished, ...data],
    ...(Object.keys(metadata).length === 0 ? {} : { metadata }),
  };
}

/**
 * Resolves stream-only UI extras (`data-*`, `message-metadata`, and unfinished
 * text/reasoning for a failed pass) without rereading World streams when
 * `parts` or `extras` (without `streams`) are provided, and respecting
 * `streams.cursors` when reading incrementally.
 */
async function withExtras(input: TurnSaveInput<AiMessage>): Promise<AiMessage> {
  if (input.parts !== undefined) {
    // SAFETY: callers pass ModelCallStreamPart[] collected from the pass stream.
    const parts = input.parts as readonly ModelCallStreamPart[];

    const extras = await collectExtrasFromParts(parts, {
      ...(input.extras === undefined ? {} : { previous: input.extras }),
      includeUnfinished: input.partial !== undefined,
    });

    return mergeExtras(input.message, extras);
  }

  if (input.streams === undefined) {
    return input.extras === undefined
      ? input.message
      : mergeExtras(input.message, input.extras);
  }

  let accumulated: TurnStreamExtras = input.extras ?? EMPTY_STREAM_EXTRAS;
  const cursors = input.streams.cursors;

  for (const namespace of input.streams.streamIds) {
    const cursor = cursors?.[namespace] ?? 0;

    const snapshot = await collectStreamSnapshot(input.streams.workflowRunId, {
      namespace,
      cursor,
      previous: accumulated,
      includeUnfinished: namespace === input.partial?.streamId,
    });

    accumulated = snapshot.extras;
  }

  return mergeExtras(input.message, accumulated);
}

/** Failures a retry can't fix: the same call fails the same way. */
const PERMANENT_KINDS: ReadonlySet<DbErrorKind> = new Set<DbErrorKind>([
  "forbidden",
  "not_found",
  "validation",
  "conflict",
  "foreign_key",
  "check",
  "not_null",
  "exclusion",
  "invalid_input",
  "invalid_value",
  "invalid_request",
  "max_affected",
  "multiple_rows",
  "configuration",
  "unsupported",
]);

/**
 * Maps a database failure to the Workflow SDK's step errors: a permanent one
 * (`forbidden`, `not_found`, `validation`, `conflict` and the other constraint
 * kinds) becomes a `FatalError` so the step stops retrying; `rate_limited` and
 * `quota_exceeded` become a `RetryableError` that waits their `retryAfter`. Any
 * other error (a network failure, a timeout) is returned as it is, so the step
 * keeps its default retries.
 */
export function durableStepError(error: unknown): unknown {
  if (!(error instanceof DbException)) {
    return error;
  }

  const { kind } = error.error;

  if (PERMANENT_KINDS.has(kind)) {
    return new FatalError(error.message);
  }

  if (kind === "rate_limited" || kind === "quota_exceeded") {
    const seconds =
      "retryAfter" in error.error ? error.error.retryAfter : undefined;

    return new RetryableError(
      error.message,
      seconds === undefined ? {} : { retryAfter: seconds * 1000 },
    );
  }

  return error;
}

async function mapped<T>(run: () => Promise<T>): Promise<T> {
  try {
    return await run();
  } catch (error) {
    throw durableStepError(error);
  }
}

async function claim(chats: AiChat, input: TurnClaimInput): Promise<TurnClaim> {
  const claimed = await chats.runs
    .claim({
      chatId: input.threadId,
      streamId: input.streamId,
      ...(input.model === undefined ? {} : { model: input.model }),
      ...(input.messageId === undefined ? {} : { messageId: input.messageId }),
      ...(input.engine === undefined ? {} : { engine: input.engine }),
      ...(input.externalRunId === undefined
        ? {}
        : { externalRunId: input.externalRunId }),
    })
    .orThrow();

  const { displaced } = claimed;

  return {
    claimed: claimed.claimed,
    streamId: claimed.streamId ?? input.streamId,
    ...(claimed.runId === undefined ? {} : { runId: claimed.runId }),
    ...(displaced?.streamId === undefined
      ? {}
      : {
          displaced: {
            runId: displaced.runId,
            streamId: displaced.streamId,
            engine: displaced.engine,
            ...(displaced.externalRunId === undefined
              ? {}
              : { externalRunId: displaced.externalRunId }),
          },
        }),
    ...(claimed.stopRequested === true ? { stopRequested: true } : {}),
  };
}

/**
 * Saves a turn's answer (service role) with its AI SDK form next to the
 * canonical one. The message id is the idempotency key: a retried step, or the
 * save after the next agent pass, updates the same message.
 */
async function save(
  chats: AiChat,
  input: TurnSaveInput<AiMessage>,
): Promise<void> {
  const { parentId } = input;

  if (parentId === null) {
    throw new DbException(
      dbError("validation", "An answer needs the message it answers.", {
        code: "AI_MESSAGE_PARENT_REQUIRED",
        issues: [{ message: "parentId is null.", path: ["parentId"] }],
      }),
    );
  }

  const message = await withExtras(input);

  await chats.messages
    .saveAssistant({
      chatId: input.threadId,
      message,
      options: {
        parentId,
        status: input.status,
        ...(input.model === undefined ? {} : { model: input.model }),
        format: AI_SDK_UI_FORMAT,
        native: toUIMessage(message),
        ...(input.runId === undefined ? {} : { runId: input.runId }),
      },
    })
    .orThrow();
}

async function recordApprovals(
  chats: AiChat,
  input: TurnApprovalsInput,
): Promise<void> {
  if (input.requests.length === 0) {
    return;
  }

  const mappedRequests = input.requests.map((request) => ({
    approvalId: request.approvalId,
    tool: request.toolName,
    toolCallId: request.toolCallId,
    input: request.input,
    ...(input.runId === undefined ? {} : { runId: input.runId }),
    messageId: input.messageId,
    ...(request.signature === undefined
      ? {}
      : { signature: request.signature }),
  }));

  if (
    mappedRequests.length > 1 &&
    typeof chats.approvals.requestAll === "function"
  ) {
    const batched = await chats.approvals.requestAll({
      chatId: input.threadId,
      requests: mappedRequests,
    });

    if (batched.ok) {
      return;
    }

    // Fall back to single-item recording when an older v11 database does not
    // yet define `record_ai_tool_approvals` (PostgREST PGRST202 -> not_found).
    if (batched.error.kind !== "not_found") {
      throw new DbException(batched.error);
    }
  }

  for (const request of mappedRequests) {
    await chats.approvals
      .request({ chatId: input.threadId, request })
      .orThrow();
  }
}

async function decisionsOf(
  chats: AiChat,
  input: TurnDecisionsInput,
): Promise<TurnDecision[]> {
  const rows = await chats.approvals
    .list({ chatId: input.threadId, approvalIds: input.approvalIds })
    .orThrow();

  return rows.flatMap((row) =>
    row.decision === "pending"
      ? []
      : [
          {
            approvalId: row.approvalId,
            approved: row.decision === "approved",
            ...(row.reason === undefined ? {} : { reason: row.reason }),
          },
        ],
  );
}

/**
 * Denies the approvals of `input` that are still pending, as the service role,
 * and returns every decision they have afterwards. One that was decided in the
 * meantime keeps its decision.
 */
async function expireApprovals(
  chats: AiChat,
  input: TurnExpireInput,
): Promise<TurnDecision[]> {
  const rows = await chats.approvals
    .list({ chatId: input.threadId, approvalIds: input.approvalIds })
    .orThrow();

  for (const row of rows) {
    if (row.decision !== "pending") {
      continue;
    }

    const denied = await chats.approvals.decide({
      approvalId: row.approvalId,
      approved: false,
      reason: input.reason,
    });

    if (!denied.ok && !isRaised(denied.error, "AI_APPROVAL_DECIDED")) {
      throw new DbException(denied.error);
    }
  }

  return decisionsOf(chats, input);
}

async function release(
  chats: AiChat,
  input: TurnReleaseInput,
  options: AiChatTurnStoreOptions,
): Promise<void> {
  const { usage } = input;

  await chats.runs
    .release({
      chatId: input.threadId,
      streamId: input.streamId,
      ...runRelease(input.status, usage, input.error),
    })
    .orThrow();

  if (
    usage !== undefined &&
    usage.costMicroUsd === undefined &&
    usage.generationIds.length > 0 &&
    options.enqueueCostBackfill !== undefined
  ) {
    await options.enqueueCostBackfill({
      generationIds: usage.generationIds,
      ...(input.runId === undefined ? {} : { runId: input.runId }),
      ...(input.organizationId === undefined
        ? {}
        : { organizationId: input.organizationId }),
    });
  }
}

/**
 * The AI chat block as a `TurnStore`, with database errors mapped to the
 * Workflow SDK's `FatalError` and `RetryableError`. Pass the block on the
 * service role.
 */
export function aiChatTurnStore(
  chats: AiChat,
  options: AiChatTurnStoreOptions = {},
): TurnStore<AiMessage> {
  return {
    apiVersion: 1,
    claim: (input) => mapped(() => claim(chats, input)),
    save: (input) => mapped(() => save(chats, input)),
    requestApprovals: (input) => mapped(() => recordApprovals(chats, input)),
    decisions: (input) => mapped(() => decisionsOf(chats, input)),
    expireApprovals: (input) => mapped(() => expireApprovals(chats, input)),
    release: (input) => mapped(() => release(chats, input, options)),
  };
}

/**
 * Runs one durable turn step against the AI chat block (`aiChatTurnStore`).
 * Call it from the one `"use step"` function of a workflow, so every store call
 * of `durableTurn` or the turn blocks is recorded and retried with one step
 * definition.
 */
export function runDurableStep<K extends TurnStepName>(
  chats: AiChat,
  name: K,
  input: TurnStepInput<K, AiMessage>,
  options: AiChatTurnStoreOptions = {},
): Promise<TurnStepOutput<K>> {
  return runTurnStep(aiChatTurnStore(chats, options), name, input);
}
