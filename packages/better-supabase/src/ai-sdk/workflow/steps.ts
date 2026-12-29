import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessageChunk } from "ai";

import { normalizeUIMessageStreamParts } from "@ai-sdk/workflow";
import { FatalError, RetryableError } from "workflow";
import { getRun } from "workflow/api";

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
} from "../turn-store.ts";

import { isRecord } from "../../core/block-helpers.ts";
import { DbException } from "../../core/db-exception.ts";
import { dbError, isRaised } from "../../core/errors.ts";
import { AI_SDK_UI_FORMAT, toUIMessage } from "../messages.ts";
import { runTurnStep } from "../turn-store.ts";
import { runRelease } from "../usage.ts";
import { createWorkflowToUIChunkTransform } from "./ui-stream.ts";

export interface AiChatTurnStoreOptions {
  /**
   * Called with the cost backfill payload when the gateway hasn't reported a
   * cost yet.
   */
  readonly enqueueCostBackfill?: (
    payload: CostBackfillPayload,
  ) => Promise<unknown>;
}

interface UIExtras {
  readonly data: AiDataPart[];
  readonly metadata: Record<string, unknown>;
  /** The text and reasoning of the step a failed pass did not finish. */
  readonly unfinished: (AiTextPart | AiReasoningPart)[];
}

/**
 * The chunks of `stream`, one at a time.
 *
 * @yields {UIMessageChunk} Each chunk, until the stream ends.
 */
async function* chunksOf(
  stream: ReadableStream<UIMessageChunk>,
): AsyncGenerator<UIMessageChunk> {
  const reader = stream.getReader();

  for (;;) {
    const next = await reader.read();

    if (next.done) {
      return;
    }

    yield next.value;
  }
}

function recordUiExtra(
  chunk: Record<string, unknown>,
  data: Map<string, AiDataPart>,
  metadata: Record<string, unknown>,
): boolean {
  const type = typeof chunk["type"] === "string" ? chunk["type"] : "";

  if (type === "message-metadata" && isRecord(chunk["messageMetadata"])) {
    Object.assign(metadata, chunk["messageMetadata"]);

    return true;
  }

  if (type.startsWith("data-") && "data" in chunk) {
    if (chunk["transient"] === true) {
      return true;
    }

    const name = type.slice("data-".length);
    const id = typeof chunk["id"] === "string" ? chunk["id"] : undefined;

    // A later chunk with the same id replaces the earlier one, preserving
    // first-seen order in the Map.
    data.set(`${name}:${id ?? data.size}`, {
      type: "data",
      name,
      ...(id === undefined ? {} : { id }),
      data: chunk["data"],
    });

    return true;
  }

  return false;
}

/**
 * Keeps the text and reasoning of the step that is open in `open`, keyed by
 * kind and id in stream order. A step that starts or finishes empties it: a
 * finished step is in the model messages already.
 */
function recordUnfinished(
  chunk: Record<string, unknown>,
  open: Map<string, AiTextPart | AiReasoningPart>,
): void {
  const { type, id, delta } = chunk;

  if (type === "start-step" || type === "finish-step") {
    open.clear();

    return;
  }

  if (
    (type !== "text-delta" && type !== "reasoning-delta") ||
    typeof id !== "string" ||
    typeof delta !== "string" ||
    delta === ""
  ) {
    return;
  }

  const kind = type === "text-delta" ? "text" : "reasoning";
  const key = `${kind}:${id}`;

  open.set(key, {
    type: kind,
    text: (open.get(key)?.text ?? "") + delta,
    state: "done",
  });
}

/**
 * What only the UI stream carries: the persistent `data-*` parts and the
 * message metadata of every segment and, for the segment of a pass that threw
 * (`partial`), the text of the step it did not finish. All of it is read
 * through the same `createWorkflowToUIChunkTransform` path that live delivery
 * and resume use. Read failures propagate so the workflow step can retry
 * instead of silently saving a model-only message.
 */
async function uiExtras(
  workflowRunId: string,
  streamIds: readonly string[],
  partial: string | undefined,
): Promise<UIExtras> {
  const data = new Map<string, AiDataPart>();
  const metadata: Record<string, unknown> = {};
  const open = new Map<string, AiTextPart | AiReasoningPart>();

  for (const namespace of streamIds) {
    const raw = getRun(workflowRunId).getReadable<ModelCallStreamPart>({
      namespace,
    });

    const chunks = raw.pipeThrough(createWorkflowToUIChunkTransform());

    for await (const chunk of normalizeUIMessageStreamParts(chunksOf(chunks))) {
      if (!isRecord(chunk)) {
        continue;
      }

      if (!recordUiExtra(chunk, data, metadata) && namespace === partial) {
        recordUnfinished(chunk, open);
      }
    }
  }

  return { data: [...data.values()], metadata, unfinished: [...open.values()] };
}

async function withExtras(input: TurnSaveInput<AiMessage>): Promise<AiMessage> {
  if (input.streams === undefined) {
    return input.message;
  }

  const extras = await uiExtras(
    input.streams.workflowRunId,
    input.streams.streamIds,
    input.partial?.streamId,
  );

  const metadata = { ...input.message.metadata, ...extras.metadata };

  return {
    ...input.message,
    parts: [...input.message.parts, ...extras.unfinished, ...extras.data],
    ...(Object.keys(metadata).length === 0 ? {} : { metadata }),
  };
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
  for (const request of input.requests) {
    await chats.approvals
      .request({
        chatId: input.threadId,
        request: {
          approvalId: request.approvalId,
          tool: request.toolName,
          toolCallId: request.toolCallId,
          input: request.input,
          ...(input.runId === undefined ? {} : { runId: input.runId }),
          messageId: input.messageId,
          ...(request.signature === undefined
            ? {}
            : { signature: request.signature }),
        },
      })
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
async function expire(
  chats: AiChat,
  input: TurnExpireInput,
): Promise<TurnDecision[]> {
  const query = { chatId: input.threadId, approvalIds: input.approvalIds };
  const rows = await chats.approvals.list(query).orThrow();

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

  return decisionsOf(chats, {
    threadId: input.threadId,
    approvalIds: input.approvalIds,
  });
}

async function release(
  chats: AiChat,
  input: TurnReleaseInput,
  options: AiChatTurnStoreOptions,
): Promise<void> {
  await chats.runs
    .release({
      chatId: input.threadId,
      streamId: input.streamId,
      ...runRelease(input.status, input.usage, input.error),
    })
    .orThrow();
  const { usage } = input;

  if (
    usage !== undefined &&
    usage.costMicroUsd === undefined &&
    usage.generationIds.length > 0 &&
    options.enqueueCostBackfill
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
 * The AI chat block as a `TurnStore`, on the block's service transport. A
 * permanent database error throws a `FatalError`, a rate limit a
 * `RetryableError`, and any other error is thrown as it is, so the workflow
 * step that called the store retries it.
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
    expireApprovals: (input) => mapped(() => expire(chats, input)),
    release: (input) => mapped(() => release(chats, input, options)),
  };
}

/**
 * Runs one of a durable turn's database steps on the AI chat block. Call it
 * from the app's one `"use step"` function, so the Workflow SDK records and
 * retries each call.
 */
export function runDurableStep<K extends TurnStepName>(
  chats: AiChat,
  name: K,
  input: TurnStepInput<K, AiMessage>,
  options: AiChatTurnStoreOptions = {},
): Promise<TurnStepOutput<K>> {
  return runTurnStep(aiChatTurnStore(chats, options), name, input);
}
