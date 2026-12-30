import type { UIMessageChunk } from "ai";

import type {
  AssistantAnswer,
  AssistantFinish,
} from "../chat/assistant-types.ts";
import type { ResponsesEcho } from "./responses-input.ts";

import { approvalsWaiting } from "../chat/continuation.ts";
import { chunksOf, textOfJson } from "./caller.ts";
import { responseIdOf } from "./responses-input.ts";

type ItemStatus = "in_progress" | "completed" | "incomplete";

/** An output item of a response. */
export type ResponsesItem =
  | {
      readonly type: "message";
      readonly id: string;
      readonly status: ItemStatus;
      readonly role: "assistant";
      readonly content: readonly {
        readonly type: "output_text";
        readonly text: string;
        readonly annotations: readonly unknown[];
      }[];
    }
  | {
      readonly type: "function_call";
      readonly id: string;
      readonly call_id: string;
      readonly name: string;
      readonly arguments: string;
      readonly status: ItemStatus;
    };

/** An Open Responses `ResponseResource`. */
export interface ResponsesResource {
  readonly id: string;
  readonly object: "response";
  readonly created_at: number;
  readonly completed_at: number | null;
  readonly status: "in_progress" | "completed" | "failed" | "incomplete";
  readonly incomplete_details: { readonly reason: string } | null;
  readonly error: { readonly code: string; readonly message: string } | null;
  readonly output: readonly ResponsesItem[];
  readonly usage: Readonly<Record<string, unknown>> | null;
  readonly [field: string]: unknown;
}

/** A streaming event; its `sequence_number` orders the stream. */
export interface ResponsesEvent {
  readonly type: string;
  readonly sequence_number: number;
  readonly response?: ResponsesResource;
  readonly [field: string]: unknown;
}

const GENERIC_ERROR = "The answer could not be finished.";

const seconds = (): number => Math.floor(Date.now() / 1000);

function responsesUsageOf(
  finish: AssistantFinish | undefined,
): ResponsesResource["usage"] {
  const usage = finish?.usage;

  return usage === undefined
    ? null
    : {
        input_tokens: usage.inputTokens,
        input_tokens_details: { cached_tokens: usage.cacheReadTokens },
        output_tokens: usage.outputTokens,
        output_tokens_details: { reasoning_tokens: usage.reasoningTokens },
        total_tokens: usage.totalTokens,
      };
}

const INCOMPLETE_REASONS: Readonly<Record<string, string>> = {
  length: "max_output_tokens",
  "content-filter": "content_filter",
};

/** Why a response stopped early, or `undefined` when it did not. */
function incompleteReason(
  finish: AssistantFinish,
  finishReason: string | undefined,
): string | undefined {
  if (finish.status === "cancelled") {
    return "cancelled";
  }

  if (approvalsWaiting(finish.message)) {
    return "approval_required";
  }

  return finishReason === undefined
    ? undefined
    : INCOMPLETE_REASONS[finishReason];
}

interface OpenMessage {
  readonly id: string;
  readonly index: number;
  text: string;
}

/** Builds the response and its events from UI message chunks. */
class Transcoder {
  readonly #id: string;
  readonly #answerId: string;
  readonly #echo: ResponsesEcho;
  readonly #createdAt = seconds();
  readonly #output: ResponsesItem[] = [];
  readonly #open = new Map<string, OpenMessage>();
  #sequence = 0;

  constructor(answer: AssistantAnswer, echo: ResponsesEcho) {
    this.#answerId = answer.runId ?? answer.messageId;
    this.#id = responseIdOf(this.#answerId);
    this.#echo = echo;
  }

  resource(
    over: Partial<
      Pick<
        ResponsesResource,
        "status" | "completed_at" | "incomplete_details" | "error" | "usage"
      >
    > = {},
  ): ResponsesResource {
    const echo = this.#echo;

    return {
      id: this.#id,
      object: "response",
      created_at: this.#createdAt,
      completed_at: null,
      status: "in_progress",
      incomplete_details: null,
      model: echo.model,
      previous_response_id: echo.previousResponseId,
      instructions: echo.instructions,
      output: [...this.#output],
      error: null,
      tools: echo.tools,
      tool_choice: echo.toolChoice,
      truncation: echo.truncation,
      parallel_tool_calls: true,
      text: { format: { type: "text" } },
      top_p: echo.topP,
      presence_penalty: echo.presencePenalty,
      frequency_penalty: echo.frequencyPenalty,
      top_logprobs: 0,
      temperature: echo.temperature,
      reasoning: null,
      usage: null,
      max_output_tokens: echo.maxOutputTokens,
      max_tool_calls: null,
      store: echo.store,
      background: false,
      service_tier: "default",
      metadata: echo.metadata,
      safety_identifier: echo.safetyIdentifier,
      prompt_cache_key: echo.promptCacheKey,
      ...over,
    };
  }

  event(
    type: string,
    fields: Readonly<Record<string, unknown>>,
  ): ResponsesEvent {
    const sequence = this.#sequence;
    this.#sequence += 1;

    return { type, sequence_number: sequence, ...fields };
  }

  #message(open: OpenMessage, status: ItemStatus): ResponsesItem {
    return {
      type: "message",
      id: open.id,
      status,
      role: "assistant",
      content:
        status === "in_progress"
          ? []
          : [{ type: "output_text", text: open.text, annotations: [] }],
    };
  }

  *#textStart(chunkId: string): Generator<ResponsesEvent> {
    const index = this.#output.length;

    const open: OpenMessage = {
      id: `msg_${this.#answerId}_${String(index)}`,
      index,
      text: "",
    };

    const item = this.#message(open, "in_progress");
    this.#open.set(chunkId, open);
    this.#output.push(item);

    yield this.event("response.output_item.added", {
      output_index: index,
      item,
    });

    yield this.event("response.content_part.added", {
      item_id: open.id,
      output_index: index,
      content_index: 0,
      part: { type: "output_text", text: "", annotations: [] },
    });
  }

  *#textDelta(chunkId: string, delta: string): Generator<ResponsesEvent> {
    const open = this.#open.get(chunkId);

    if (open === undefined || delta === "") {
      return;
    }

    open.text += delta;

    yield this.event("response.output_text.delta", {
      item_id: open.id,
      output_index: open.index,
      content_index: 0,
      delta,
    });
  }

  *#textEnd(
    chunkId: string,
    status: "completed" | "incomplete",
  ): Generator<ResponsesEvent> {
    const open = this.#open.get(chunkId);

    if (open === undefined) {
      return;
    }

    this.#open.delete(chunkId);
    const item = this.#message(open, status);
    this.#output[open.index] = item;

    const at = { item_id: open.id, output_index: open.index, content_index: 0 };

    yield this.event("response.output_text.done", { ...at, text: open.text });
    yield this.event("response.content_part.done", {
      ...at,
      part: { type: "output_text", text: open.text, annotations: [] },
    });
    yield this.event("response.output_item.done", {
      output_index: open.index,
      item,
    });
  }

  *#call(
    callId: string,
    name: string,
    input: unknown,
  ): Generator<ResponsesEvent> {
    const index = this.#output.length;
    const id = `fc_${this.#answerId}_${String(index)}`;
    const args = textOfJson(input);

    const item = (text: string, status: ItemStatus): ResponsesItem => ({
      type: "function_call",
      id,
      call_id: callId,
      name,
      arguments: text,
      status,
    });

    const done = item(args, "completed");
    this.#output.push(done);

    yield this.event("response.output_item.added", {
      output_index: index,
      item: item("", "in_progress"),
    });
    yield this.event("response.function_call_arguments.delta", {
      item_id: id,
      output_index: index,
      delta: args,
    });
    yield this.event("response.function_call_arguments.done", {
      item_id: id,
      output_index: index,
      arguments: args,
    });
    yield this.event("response.output_item.done", {
      output_index: index,
      item: done,
    });
  }

  /**
   * The events of one chunk. Only text and calls of the caller's own tools
   * reach the caller; the agent's tools and reasoning stay on the server.
   *
   * @yields {ResponsesEvent} The streaming events, in order
   */
  *events(chunk: UIMessageChunk): Generator<ResponsesEvent> {
    if (chunk.type === "text-start") {
      yield* this.#textStart(chunk.id);
    } else if (chunk.type === "text-delta") {
      yield* this.#textDelta(chunk.id, chunk.delta);
    } else if (chunk.type === "text-end") {
      yield* this.#textEnd(chunk.id, "completed");
    } else if (chunk.type === "reset-step") {
      yield* this.close();
    } else if (
      chunk.type === "tool-input-available" &&
      chunk.toolMetadata?.["clientTool"] === true
    ) {
      yield* this.#call(chunk.toolCallId, chunk.toolName, chunk.input);
    }
  }

  /**
   * Ends the messages a stopped answer left open.
   *
   * @yields {ResponsesEvent} The end events
   */
  *close(): Generator<ResponsesEvent> {
    for (const chunkId of this.#open.keys()) {
      yield* this.#textEnd(chunkId, "incomplete");
    }
  }
}

/**
 * The events of one response.
 *
 * @yields {ResponsesEvent} `response.created`, the items, then the response's
 *   last state
 */
export async function* responsesEvents(
  answer: AssistantAnswer,
  echo: ResponsesEcho,
): AsyncGenerator<ResponsesEvent, void> {
  const transcoder = new Transcoder(answer, echo);

  yield transcoder.event("response.created", {
    response: transcoder.resource(),
  });
  yield transcoder.event("response.in_progress", {
    response: transcoder.resource(),
  });

  let failure: string | undefined;
  let finishReason: string | undefined;

  try {
    for await (const chunk of chunksOf(answer.chunks)) {
      if (chunk.type === "error") {
        failure = chunk.errorText;
      } else if (failure === undefined) {
        if (chunk.type === "finish") {
          finishReason = chunk.finishReason;
        }

        yield* transcoder.events(chunk);
      }
    }
  } catch {
    failure ??= GENERIC_ERROR;
  }

  const finish = await answer.finished().catch(() => undefined);
  const usage = responsesUsageOf(finish);
  yield* transcoder.close();

  if (
    finish === undefined ||
    finish.status === "failed" ||
    (failure !== undefined && finish.status !== "cancelled")
  ) {
    const message = failure ?? GENERIC_ERROR;

    yield transcoder.event("error", {
      error: { type: "model_error", code: "model_error", message, param: null },
    });
    yield transcoder.event("response.failed", {
      response: transcoder.resource({
        status: "failed",
        error: { code: "model_error", message },
        usage,
      }),
    });

    return;
  }

  const reason = incompleteReason(finish, finishReason);

  yield reason === undefined
    ? transcoder.event("response.completed", {
        response: transcoder.resource({
          status: "completed",
          completed_at: seconds(),
          usage,
        }),
      })
    : transcoder.event("response.incomplete", {
        response: transcoder.resource({
          status: "incomplete",
          incomplete_details: { reason },
          usage,
        }),
      });
}
