import type { UIMessage, UIMessageChunk } from "ai";

import { getToolName, isToolUIPart } from "ai";

import type {
  JsonPatchOperation,
  JsonValue,
} from "../../blocks/versions/json-patch.ts";
import type {
  AssistantAnswer,
  AssistantFinish,
} from "../chat/assistant-types.ts";
import type { AgUiInput } from "./ag-ui-input.ts";

import { createPatch } from "../../blocks/versions/json-patch.ts";
import { SPEC_PINS } from "../../core/spec-pins.ts";
import { clientCallsWaiting } from "../chat/continuation.ts";
import { DENIED_TOOL_OUTPUT } from "../messages.ts";
import { chunksOf, textOfJson } from "./caller.ts";

/** An approval the next run has to answer. */
export interface AgUiInterrupt {
  readonly id: string;
  readonly reason: "approval";
  readonly message?: string;
  readonly toolCallId: string;
  readonly responseSchema: Readonly<Record<string, unknown>>;
}

export type AgUiOutcome =
  | {
      readonly type: "success";
      readonly pendingToolCallIds?: readonly string[];
    }
  | {
      readonly type: "interrupt";
      readonly interrupts: readonly AgUiInterrupt[];
    }
  | { readonly type: "cancelled" };

/** The token counts of the whole run. */
export interface AgUiUsage {
  readonly model: string;
  readonly inputTokens: number;
  readonly outputTokens: number;
  readonly totalTokens: number;
  readonly reasoningTokens: number;
  readonly cachedInputTokens: number;
  readonly cacheWriteInputTokens: number;
}

/** The AG-UI 1.0 events `createAgUiHandler` sends. */
export type AgUiEvent =
  | {
      readonly type: "RUN_STARTED";
      readonly threadId: string;
      readonly runId: string;
      readonly protocolVersion: string;
      readonly parentRunId?: string;
    }
  | {
      readonly type: "TEXT_MESSAGE_START";
      readonly messageId: string;
      readonly role: "assistant";
    }
  | {
      readonly type: "REASONING_MESSAGE_START";
      readonly messageId: string;
      readonly role: "reasoning";
    }
  | {
      readonly type: "TEXT_MESSAGE_CONTENT" | "REASONING_MESSAGE_CONTENT";
      readonly messageId: string;
      readonly delta: string;
    }
  | {
      readonly type:
        | "TEXT_MESSAGE_END"
        | "REASONING_START"
        | "REASONING_MESSAGE_END"
        | "REASONING_END";
      readonly messageId: string;
    }
  | {
      readonly type: "TOOL_CALL_START";
      readonly toolCallId: string;
      readonly toolCallName: string;
    }
  | {
      readonly type: "TOOL_CALL_ARGS";
      readonly toolCallId: string;
      readonly delta: string;
    }
  | { readonly type: "TOOL_CALL_END"; readonly toolCallId: string }
  | {
      readonly type: "TOOL_CALL_RESULT";
      readonly messageId: string;
      readonly toolCallId: string;
      readonly content: string;
      readonly role: "tool";
    }
  | { readonly type: "STATE_SNAPSHOT"; readonly snapshot: JsonValue }
  | {
      readonly type: "STATE_DELTA";
      readonly delta: readonly JsonPatchOperation[];
    }
  | {
      readonly type: "RUN_FINISHED";
      readonly threadId: string;
      readonly runId: string;
      readonly outcome: AgUiOutcome;
      readonly usage?: readonly AgUiUsage[];
    }
  | {
      readonly type: "RUN_ERROR";
      readonly message: string;
      readonly code?: string;
    };

/** A finished tool call, for the state a front end shares with the agent. */
export interface AgUiToolResult {
  readonly toolCallId: string;
  readonly toolName: string;
  readonly output: unknown;
}

/**
 * The shared state after a tool call, from the one before it, or `undefined`
 * when the call changes nothing. The first state is the caller's own `state`.
 */
export type AgUiState = (
  state: JsonValue | undefined,
  result: AgUiToolResult,
) => JsonValue | undefined;

const APPROVAL_SCHEMA = {
  type: "object",
  properties: { approved: { type: "boolean" }, reason: { type: "string" } },
  required: ["approved"],
};

const GENERIC_ERROR = "The answer could not be finished.";

const contentOf = (output: unknown): string =>
  typeof output === "string" ? output : textOfJson(output);

function interruptsOf(message: UIMessage): AgUiInterrupt[] {
  return message.parts.flatMap((part): AgUiInterrupt[] => {
    if (!isToolUIPart(part) || part.state !== "approval-requested") {
      return [];
    }

    const { id, requestReason } = part.approval;

    return [
      {
        id,
        reason: "approval",
        ...(requestReason === undefined ? {} : { message: requestReason }),
        toolCallId: part.toolCallId,
        responseSchema: APPROVAL_SCHEMA,
      },
    ];
  });
}

function outcomeOf(finish: AssistantFinish): AgUiOutcome {
  if (finish.status === "cancelled") {
    return { type: "cancelled" };
  }

  const interrupts = interruptsOf(finish.message);

  if (interrupts.length > 0) {
    return { type: "interrupt", interrupts };
  }

  const pending = clientCallsWaiting(finish.message);

  return {
    type: "success",
    ...(pending.length === 0 ? {} : { pendingToolCallIds: pending }),
  };
}

function agUiUsageOf(finish: AssistantFinish): {
  usage?: readonly AgUiUsage[];
} {
  const { usage, model } = finish;

  return usage === undefined
    ? {}
    : {
        usage: [
          {
            model,
            inputTokens: usage.inputTokens,
            outputTokens: usage.outputTokens,
            totalTokens: usage.totalTokens,
            reasoningTokens: usage.reasoningTokens,
            cachedInputTokens: usage.cacheReadTokens,
            cacheWriteInputTokens: usage.cacheWriteTokens,
          },
        ],
      };
}

/** Turns UI message chunks into AG-UI events, and closes what it opened. */
class Transcoder {
  /** Open text and reasoning blocks by chunk id, with their message id. */
  readonly #open = new Map<
    string,
    { kind: "text" | "reasoning"; id: string }
  >();
  /** Open tool calls, with whether any arguments were sent. */
  readonly #calls = new Map<string, { args: boolean }>();
  readonly #names = new Map<string, string>();
  readonly #prefix: string;
  readonly #reduce: AgUiState | undefined;
  #state: JsonValue | undefined;
  #blocks = 0;

  constructor(
    prefix: string,
    state: JsonValue | undefined,
    reduce: AgUiState | undefined,
  ) {
    this.#prefix = prefix;
    this.#state = state;
    this.#reduce = reduce;
  }

  /** Names the calls of an answer this run continues. */
  remember(message: UIMessage | undefined): void {
    for (const part of message?.parts ?? []) {
      if (isToolUIPart(part)) {
        this.#names.set(part.toolCallId, getToolName(part));
      }
    }
  }

  *#start(kind: "text" | "reasoning", chunkId: string): Generator<AgUiEvent> {
    const id = `${this.#prefix}:${String((this.#blocks += 1))}`;
    this.#open.set(`${kind}:${chunkId}`, { kind, id });

    if (kind === "text") {
      yield { type: "TEXT_MESSAGE_START", messageId: id, role: "assistant" };

      return;
    }

    yield { type: "REASONING_START", messageId: id };
    yield { type: "REASONING_MESSAGE_START", messageId: id, role: "reasoning" };
  }

  *#delta(
    kind: "text" | "reasoning",
    chunkId: string,
    delta: string,
  ): Generator<AgUiEvent> {
    const block = this.#open.get(`${kind}:${chunkId}`);

    if (block !== undefined && delta !== "") {
      yield {
        type:
          kind === "text"
            ? "TEXT_MESSAGE_CONTENT"
            : "REASONING_MESSAGE_CONTENT",
        messageId: block.id,
        delta,
      };
    }
  }

  *#end(key: string): Generator<AgUiEvent> {
    const block = this.#open.get(key);

    if (block === undefined) {
      return;
    }

    this.#open.delete(key);

    if (block.kind === "text") {
      yield { type: "TEXT_MESSAGE_END", messageId: block.id };

      return;
    }

    yield { type: "REASONING_MESSAGE_END", messageId: block.id };
    yield { type: "REASONING_END", messageId: block.id };
  }

  *#callStart(toolCallId: string, toolName: string): Generator<AgUiEvent> {
    if (this.#calls.has(toolCallId)) {
      return;
    }

    this.#calls.set(toolCallId, { args: false });
    this.#names.set(toolCallId, toolName);

    yield { type: "TOOL_CALL_START", toolCallId, toolCallName: toolName };
  }

  *#callEnd(toolCallId: string, input?: unknown): Generator<AgUiEvent> {
    const call = this.#calls.get(toolCallId);

    if (call === undefined) {
      return;
    }

    if (!call.args && input !== undefined) {
      yield { type: "TOOL_CALL_ARGS", toolCallId, delta: contentOf(input) };
    }

    this.#calls.delete(toolCallId);
    yield { type: "TOOL_CALL_END", toolCallId };
  }

  *#result(toolCallId: string, content: string): Generator<AgUiEvent> {
    yield {
      type: "TOOL_CALL_RESULT",
      messageId: `${this.#prefix}:${toolCallId}`,
      toolCallId,
      content,
      role: "tool",
    };
  }

  *#stateAfter(toolCallId: string, output: unknown): Generator<AgUiEvent> {
    const before = this.#state;

    const after = this.#reduce?.(before, {
      toolCallId,
      toolName: this.#names.get(toolCallId) ?? "",
      output,
    });

    if (after === undefined) {
      return;
    }

    this.#state = after;

    if (before === undefined) {
      yield { type: "STATE_SNAPSHOT", snapshot: after };

      return;
    }

    const delta = createPatch(before, after);

    if (delta.length > 0) {
      yield { type: "STATE_DELTA", delta };
    }
  }

  /**
   * The events of one chunk; chunks without an AG-UI counterpart have none.
   *
   * @yields {AgUiEvent} The AG-UI events, in order
   */
  *events(chunk: UIMessageChunk): Generator<AgUiEvent> {
    switch (chunk.type) {
      case "text-start": {
        yield* this.#start("text", chunk.id);
        break;
      }

      case "text-delta": {
        yield* this.#delta("text", chunk.id, chunk.delta);
        break;
      }

      case "text-end": {
        yield* this.#end(`text:${chunk.id}`);
        break;
      }

      case "reasoning-start": {
        yield* this.#start("reasoning", chunk.id);
        break;
      }

      case "reasoning-delta": {
        yield* this.#delta("reasoning", chunk.id, chunk.delta);
        break;
      }

      case "reasoning-end": {
        yield* this.#end(`reasoning:${chunk.id}`);
        break;
      }

      case "tool-input-start": {
        yield* this.#callStart(chunk.toolCallId, chunk.toolName);
        break;
      }

      case "tool-input-delta": {
        const call = this.#calls.get(chunk.toolCallId);

        if (call !== undefined && chunk.inputTextDelta !== "") {
          call.args = true;
          yield {
            type: "TOOL_CALL_ARGS",
            toolCallId: chunk.toolCallId,
            delta: chunk.inputTextDelta,
          };
        }

        break;
      }

      case "tool-input-available": {
        yield* this.#callStart(chunk.toolCallId, chunk.toolName);
        yield* this.#callEnd(chunk.toolCallId, chunk.input);
        break;
      }

      case "tool-input-error": {
        yield* this.#callStart(chunk.toolCallId, chunk.toolName);
        yield* this.#callEnd(chunk.toolCallId, chunk.input);
        yield* this.#result(chunk.toolCallId, chunk.errorText);
        break;
      }

      case "tool-output-available": {
        if (chunk.preliminary !== true) {
          yield* this.#result(chunk.toolCallId, contentOf(chunk.output));
          yield* this.#stateAfter(chunk.toolCallId, chunk.output);
        }

        break;
      }

      case "tool-output-error": {
        yield* this.#result(chunk.toolCallId, chunk.errorText);
        break;
      }

      case "tool-output-denied": {
        yield* this.#result(chunk.toolCallId, DENIED_TOOL_OUTPUT);
        break;
      }

      // A retried step starts again, so what it opened ends here.
      case "reset-step": {
        yield* this.close();
        break;
      }

      case "abort":
      case "custom":
      case "error":
      case "file":
      case "finish":
      case "finish-step":
      case "message-metadata":
      case "reasoning-file":
      case "source-document":
      case "source-url":
      case "start":
      case "start-step":
      case "steering-message":
      case "tool-approval-request":
      case "tool-approval-response": {
        break;
      }

      default: {
        // Data parts are the app's own; AG-UI front ends read the state.
        break;
      }
    }
  }

  /**
   * Closes every block and call a stopped run left open.
   *
   * @yields {AgUiEvent} The end events
   */
  *close(): Generator<AgUiEvent> {
    for (const key of this.#open.keys()) {
      yield* this.#end(key);
    }

    for (const toolCallId of this.#calls.keys()) {
      yield* this.#callEnd(toolCallId);
    }
  }
}

/**
 * The AG-UI events of one answer.
 *
 * @yields {AgUiEvent} `RUN_STARTED`, the content, then `RUN_FINISHED` or
 *   `RUN_ERROR`
 */
export async function* agUiEvents(
  answer: AssistantAnswer,
  input: Pick<AgUiInput, "threadId" | "runId" | "parentRunId" | "state">,
  reduce?: AgUiState,
): AsyncGenerator<AgUiEvent, void> {
  const { threadId, runId, parentRunId } = input;

  yield {
    type: "RUN_STARTED",
    threadId,
    runId,
    protocolVersion: SPEC_PINS.agUi,
    ...(parentRunId === undefined ? {} : { parentRunId }),
  };

  const transcoder = new Transcoder(
    answer.runId ?? answer.messageId,
    // SAFETY: the state came out of JSON.parse.
    input.state as JsonValue | undefined,
    reduce,
  );

  transcoder.remember(answer.continues);

  let failure: string | undefined;

  try {
    for await (const chunk of chunksOf(answer.chunks)) {
      if (chunk.type === "error") {
        failure = chunk.errorText;
      } else if (failure === undefined) {
        yield* transcoder.events(chunk);
      }
    }
  } catch {
    failure ??= GENERIC_ERROR;
  }

  const finish = await answer.finished().catch(() => undefined);

  yield* transcoder.close();

  if (
    finish === undefined ||
    finish.status === "failed" ||
    (failure !== undefined && finish.status !== "cancelled")
  ) {
    yield { type: "RUN_ERROR", message: failure ?? GENERIC_ERROR };

    return;
  }

  yield {
    type: "RUN_FINISHED",
    threadId,
    runId,
    outcome: outcomeOf(finish),
    ...agUiUsageOf(finish),
  };
}
