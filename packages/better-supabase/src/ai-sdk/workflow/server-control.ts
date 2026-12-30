import { JsonToSseTransformStream } from "ai";
import { getRun, resumeHook } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type { AiChat, AiChatRecord } from "../../blocks/ai-chat/ai-chat.ts";
import type { AiRun } from "../../blocks/ai-chat/durable.ts";
import type { DbError } from "../../core/errors.ts";
import type { StreamStore } from "../../streams/store.ts";
import type { AssistantContext } from "../chat/assistant-types.ts";

import { dbError } from "../../core/errors.ts";
import { problemResponse } from "../../core/problem.ts";
import { resumeFromStore, teeToStore } from "../../streams/tee.ts";
import { badRequest } from "../http.ts";
import { WORKFLOW_ENGINE } from "./continue.ts";
import { durableSteerToken, durableStopToken } from "./turn.ts";
import {
  resumeUIStreamResponse,
  runSse,
  segmentChunks,
  uiTailIndex,
} from "./ui-stream.ts";

export function busyResponse(): Response {
  return problemResponse(
    dbError("conflict", "An answer is already being written.", {
      code: "AI_CHAT_BUSY",
    }),
  );
}

export function notDurableResponse(): Response {
  return problemResponse(
    dbError("conflict", "The approvals belong to no durable run.", {
      code: "AI_CHAT_NOT_DURABLE",
    }),
  );
}

export function notWaitingResponse(): Response {
  return problemResponse(
    dbError("conflict", "The turn is no longer waiting.", {
      code: "AI_CHAT_NOT_WAITING",
    }),
  );
}

function stopFailedResponse(): Response {
  return problemResponse(
    dbError("unexpected", "The answer could not be stopped.", {
      code: "AI_CHAT_STOP_FAILED",
    }),
  );
}

export interface DurableControlOptions {
  readonly streams: StreamStore;
  readonly streamTtl?: number | string;
  readonly onStoreError?: (error: DbError, write: "release") => void;
}

export async function releaseDurableRun(
  options: Pick<DurableControlOptions, "onStoreError">,
  context: AssistantContext,
  input: Parameters<AiChat["runs"]["release"]>[0],
): Promise<void> {
  const released = await context.chats.runs.release(input);

  if (released.ok) {
    return;
  }

  try {
    options.onStoreError?.(released.error, "release");
  } catch {
    // The callback only observes.
  }
}

export async function streamDurableSegment(
  options: Pick<DurableControlOptions, "streams" | "streamTtl">,
  context: AssistantContext,
  chat: Pick<AiChatRecord, "ownerId" | "organizationId">,
  workflowRunId: string,
  streamId: string,
  messageId: string | undefined,
): Promise<Response> {
  const tail = await uiTailIndex(workflowRunId, streamId);

  const teed = teeToStore(
    options.streams,
    streamId,
    segmentChunks(workflowRunId, streamId, messageId, 0).pipeThrough(
      new JsonToSseTransformStream(),
    ),
    {
      owner: chat.ownerId,
      ...(chat.organizationId === undefined
        ? {}
        : { tenant: chat.organizationId }),
      kind: "chat",
      ...(options.streamTtl === undefined ? {} : { ttl: options.streamTtl }),
    },
  );

  context.waitUntil?.(
    (async () => {
      await teed.persisted;
    })(),
  );

  return runSse(teed.stream, workflowRunId, tail);
}

/** The chat's running durable run, else its latest one. */
async function latestRun(
  context: AssistantContext,
  chat: AiChatRecord,
): Promise<AiRun | undefined | Response> {
  if (chat.activeRunId !== undefined) {
    const run = await context.chats.runs.get(chat.activeRunId);

    if (!run.ok) {
      return problemResponse(run.error);
    }

    return run.data;
  }

  const runs = await context.chats.runs.list({ chatId: chat.id, limit: 1 });

  if (!runs.ok) {
    return problemResponse(runs.error);
  }

  return runs.data[0];
}

export async function resumeDurableTurn(
  options: Pick<DurableControlOptions, "streams">,
  chatId: string,
  context: AssistantContext,
  resumeOptions: {
    readonly startIndex?: number;
    readonly signal?: AbortSignal;
  } = {},
): Promise<Response> {
  const chat = await context.chats.chats.get(chatId);

  if (!chat.ok) {
    return chat.error.kind === "not_found"
      ? new Response(null, { status: 204 })
      : problemResponse(chat.error);
  }

  const run = await latestRun(context, chat.data);

  if (run instanceof Response) {
    return run;
  }

  const streamId = run?.streamId;

  if (run === undefined || streamId === undefined) {
    return new Response(null, { status: 204 });
  }

  const requested = Math.trunc(resumeOptions.startIndex ?? 0);

  const workflowRunId =
    run.engine === WORKFLOW_ENGINE ? run.externalRunId : undefined;

  if (workflowRunId !== undefined) {
    const live = await resumeUIStreamResponse(workflowRunId, {
      namespace: streamId,
      ...(run.assistantMessageId === undefined
        ? {}
        : { messageId: run.assistantMessageId }),
      startIndex: requested,
      ...(resumeOptions.signal === undefined
        ? {}
        : { signal: resumeOptions.signal }),
    }).catch(() => undefined);

    // Without the World's stream, the stream store has the copy the client read.
    if (live !== undefined && live.status !== 204) {
      return live;
    }
  }

  // The store keeps UI chunks, so a negative index counts from its own length.
  let fromIdx = Math.max(0, requested);

  if (requested < 0) {
    const status = await options.streams.status(streamId);

    fromIdx = Math.max(
      0,
      (status.ok ? (status.data?.next ?? 0) : 0) + requested,
    );
  }

  const stored = await resumeFromStore(options.streams, streamId, {
    fromIdx,
    ...(resumeOptions.signal === undefined
      ? {}
      : { signal: resumeOptions.signal }),
  });

  if (!stored.ok) {
    return problemResponse(stored.error);
  }

  return stored.data === undefined
    ? new Response(null, { status: 204 })
    : runSse(stored.data, run.externalRunId);
}

/**
 * Stops the turn that waits on the chat's pending approvals. Nothing is
 * streaming then, so `runs.stop` finds no run; the turn is reached through the
 * run that asked for the approvals.
 */
async function stopWaiting(
  chatId: string,
  context: AssistantContext,
): Promise<Response> {
  const approvals = await context.chats.approvals.list({ chatId });

  if (!approvals.ok) {
    return problemResponse(approvals.error);
  }

  const runId = approvals.data.findLast(
    (row) => row.decision === "pending" && row.runId !== undefined,
  )?.runId;

  if (runId === undefined) {
    return new Response(null, { status: 204 });
  }

  const run = await context.chats.runs.get(runId);

  if (!run.ok) {
    return problemResponse(run.error);
  }

  const workflowRunId = run.data.externalRunId;

  if (run.data.engine !== WORKFLOW_ENGINE || workflowRunId === undefined) {
    return new Response(null, { status: 204 });
  }

  try {
    await resumeHook(durableStopToken(workflowRunId), {});
  } catch (cause) {
    // Without the hook the turn has ended: nothing waits any more.
    if (!HookNotFoundError.is(cause)) {
      return stopFailedResponse();
    }
  }

  return new Response(null, { status: 204 });
}

export async function stopDurableTurn(
  options: Pick<DurableControlOptions, "onStoreError">,
  chatId: string,
  context: AssistantContext,
): Promise<Response> {
  const stopped = await context.chats.runs.stop(chatId);

  if (!stopped.ok) {
    return problemResponse(stopped.error);
  }

  if (stopped.data === undefined) {
    return stopWaiting(chatId, context);
  }

  const run = await context.chats.runs.get(stopped.data.runId);

  if (!run.ok) {
    return problemResponse(run.error);
  }

  const workflowRunId = run.data.externalRunId;

  if (workflowRunId === undefined) {
    return new Response(null, { status: 204 });
  }

  try {
    await resumeHook(durableStopToken(workflowRunId), {});
  } catch {
    let cancelled = true;

    try {
      await getRun(workflowRunId).cancel();
    } catch {
      cancelled = false;
    }

    await releaseDurableRun(options, context, {
      chatId,
      streamId: stopped.data.streamId,
      status: "cancelled",
    });

    if (!cancelled) {
      return stopFailedResponse();
    }
  }

  return new Response(null, { status: 204 });
}

export async function steerDurableTurn(
  chatId: string,
  text: string,
  context: AssistantContext,
): Promise<Response> {
  if (text.trim() === "") {
    return badRequest("Expected a text.");
  }

  const notRunning = (): Response =>
    problemResponse(
      dbError("conflict", "No durable answer is being written.", {
        code: "AI_CHAT_NOT_RUNNING",
      }),
    );

  const chat = await context.chats.chats.get(chatId);

  if (!chat.ok) {
    return problemResponse(chat.error);
  }

  if (chat.data.activeRunId === undefined) {
    return notRunning();
  }

  const run = await context.chats.runs.get(chat.data.activeRunId);

  if (!run.ok) {
    return problemResponse(run.error);
  }

  const workflowRunId = run.data.externalRunId;

  if (run.data.engine !== WORKFLOW_ENGINE || workflowRunId === undefined) {
    return notRunning();
  }

  try {
    await resumeHook(durableSteerToken(workflowRunId), text);
  } catch (cause) {
    if (HookNotFoundError.is(cause)) {
      return notRunning();
    }

    throw cause;
  }

  return new Response(null, { status: 204 });
}
