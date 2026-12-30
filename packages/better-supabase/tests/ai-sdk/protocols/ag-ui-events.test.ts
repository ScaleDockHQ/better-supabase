import type { UIMessage, UIMessageChunk } from "ai";

import { describe, expect, it } from "vitest";

import type {
  AssistantAnswer,
  AssistantFinish,
} from "../../../src/ai-sdk/chat/assistant-types.ts";
import type {
  AgUiEvent,
  AgUiState,
} from "../../../src/ai-sdk/protocols/ag-ui-events.ts";

import { agUiEvents } from "../../../src/ai-sdk/protocols/ag-ui-events.ts";

const INPUT = {
  threadId: "t1",
  runId: "r1",
  parentRunId: undefined,
  state: undefined,
};

const streamOf = (
  chunks: readonly UIMessageChunk[],
  fail?: unknown,
): ReadableStream<UIMessageChunk> =>
  new ReadableStream({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      if (fail === undefined) {
        controller.close();
      } else {
        controller.error(fail);
      }
    },
  });

const finishOf = (overrides: Partial<AssistantFinish> = {}): AssistantFinish =>
  // SAFETY: a test double with the fields agUiEvents reads.
  ({
    status: "completed",
    model: "test-model",
    usage: undefined,
    message: { id: "m1", role: "assistant", parts: [] },
    ...overrides,
  }) as unknown as AssistantFinish;

const answerOf = (
  chunks: readonly UIMessageChunk[],
  options: {
    readonly finish?: AssistantFinish | "throws";
    readonly fail?: unknown;
    readonly continues?: UIMessage;
  } = {},
): AssistantAnswer =>
  // SAFETY: a test double with the fields agUiEvents reads.
  ({
    runId: undefined,
    messageId: "msg",
    continues: options.continues,
    chunks: streamOf(chunks, options.fail),
    finished: () =>
      options.finish === "throws"
        ? Promise.reject(new Error("lost"))
        : Promise.resolve(options.finish ?? finishOf()),
  }) as unknown as AssistantAnswer;

async function eventsOf(
  answer: AssistantAnswer,
  input: Parameters<typeof agUiEvents>[1] = INPUT,
  reduce?: AgUiState,
): Promise<AgUiEvent[]> {
  const events: AgUiEvent[] = [];

  for await (const event of agUiEvents(answer, input, reduce)) {
    events.push(event);
  }

  return events;
}

const types = (events: readonly AgUiEvent[]): string[] =>
  events.map((event) => event.type);

describe("agUiEvents", () => {
  it("streams reasoning blocks and skips empty deltas and unknown ids", async () => {
    const events = await eventsOf(
      answerOf([
        { type: "reasoning-start", id: "a" },
        { type: "reasoning-delta", id: "a", delta: "think" },
        { type: "reasoning-delta", id: "a", delta: "" },
        { type: "reasoning-delta", id: "missing", delta: "x" },
        { type: "reasoning-end", id: "a" },
        { type: "reasoning-end", id: "a" },
      ]),
      { ...INPUT, parentRunId: "r0" },
    );

    expect(events[0]).toMatchObject({ type: "RUN_STARTED", parentRunId: "r0" });
    expect(types(events)).toEqual([
      "RUN_STARTED",
      "REASONING_START",
      "REASONING_MESSAGE_START",
      "REASONING_MESSAGE_CONTENT",
      "REASONING_MESSAGE_END",
      "REASONING_END",
      "RUN_FINISHED",
    ]);
  });

  it("maps every kind of tool call and its result", async () => {
    const events = await eventsOf(
      answerOf([
        { type: "tool-input-start", toolCallId: "c1", toolName: "find" },
        { type: "tool-input-start", toolCallId: "c1", toolName: "find" },
        { type: "tool-input-delta", toolCallId: "c1", inputTextDelta: "" },
        { type: "tool-input-delta", toolCallId: "c9", inputTextDelta: "{}" },
        { type: "tool-input-delta", toolCallId: "c1", inputTextDelta: "{}" },
        {
          type: "tool-input-available",
          toolCallId: "c1",
          toolName: "find",
          input: {},
        },
        {
          type: "tool-output-available",
          toolCallId: "c1",
          output: "partial",
          preliminary: true,
        },
        { type: "tool-output-available", toolCallId: "c1", output: "done" },
        {
          type: "tool-input-error",
          toolCallId: "c2",
          toolName: "find",
          input: { q: 1 },
          errorText: "bad input",
        },
        { type: "tool-output-error", toolCallId: "c3", errorText: "failed" },
        { type: "tool-output-denied", toolCallId: "c4" },
      ]),
    );

    expect(types(events)).toEqual([
      "RUN_STARTED",
      "TOOL_CALL_START",
      "TOOL_CALL_ARGS",
      "TOOL_CALL_END",
      "TOOL_CALL_RESULT",
      "TOOL_CALL_START",
      "TOOL_CALL_ARGS",
      "TOOL_CALL_END",
      "TOOL_CALL_RESULT",
      "TOOL_CALL_RESULT",
      "TOOL_CALL_RESULT",
      "RUN_FINISHED",
    ]);
    expect(events[4]).toMatchObject({ content: "done" });
    expect(events[8]).toMatchObject({ toolCallId: "c2", content: "bad input" });
  });

  it("sends the state as a snapshot, then as deltas, and nothing unchanged", async () => {
    const reduce: AgUiState = (state, result) =>
      result.toolName === "skip"
        ? undefined
        : {
            count: ((state as { count?: number } | undefined)?.count ?? 0) + 1,
          };

    const call = (id: string, name: string): UIMessageChunk[] => [
      {
        type: "tool-input-available",
        toolCallId: id,
        toolName: name,
        input: {},
      },
      { type: "tool-output-available", toolCallId: id, output: { ok: true } },
    ];

    const events = await eventsOf(
      answerOf([
        ...call("a", "add"),
        ...call("b", "skip"),
        ...call("c", "add"),
      ]),
      INPUT,
      reduce,
    );

    expect(types(events).filter((type) => type.startsWith("STATE"))).toEqual([
      "STATE_SNAPSHOT",
      "STATE_DELTA",
    ]);

    const same = await eventsOf(
      answerOf(call("a", "add")),
      { ...INPUT, state: { count: 0 } },
      () => ({ count: 0 }),
    );

    expect(types(same)).not.toContain("STATE_DELTA");
  });

  it("names a continued call from the stored answer", async () => {
    const seen: string[] = [];

    await eventsOf(
      answerOf(
        [{ type: "tool-output-available", toolCallId: "old", output: 1 }],
        {
          continues: {
            id: "m0",
            role: "assistant",
            parts: [
              {
                type: "tool-lookup",
                toolCallId: "old",
                state: "input-available",
                input: {},
              },
            ],
          },
        },
      ),
      INPUT,
      (_state, result) => {
        seen.push(result.toolName);

        return;
      },
    );

    expect(seen).toEqual(["lookup"]);
  });

  it("closes open blocks and calls on a reset step and at the end", async () => {
    const events = await eventsOf(
      answerOf([
        { type: "text-start", id: "t" },
        { type: "reasoning-start", id: "r" },
        { type: "tool-input-start", toolCallId: "c", toolName: "find" },
        { type: "reset-step" },
        { type: "text-start", id: "u" },
        { type: "start-step" },
      ]),
    );

    expect(types(events)).toEqual([
      "RUN_STARTED",
      "TEXT_MESSAGE_START",
      "REASONING_START",
      "REASONING_MESSAGE_START",
      "TOOL_CALL_START",
      "TEXT_MESSAGE_END",
      "REASONING_MESSAGE_END",
      "REASONING_END",
      "TOOL_CALL_END",
      "TEXT_MESSAGE_START",
      "TEXT_MESSAGE_END",
      "RUN_FINISHED",
    ]);
  });

  it("ends in RUN_ERROR on an error chunk, a broken stream or a lost answer", async () => {
    const errored = await eventsOf(
      answerOf([
        { type: "error", errorText: "model down" },
        { type: "text-start", id: "t" },
      ]),
    );

    expect(errored.at(-1)).toEqual({
      type: "RUN_ERROR",
      message: "model down",
    });
    expect(types(errored)).not.toContain("TEXT_MESSAGE_START");

    const broken = await eventsOf(answerOf([], { fail: new Error("cut") }));

    expect(broken.at(-1)).toMatchObject({ type: "RUN_ERROR" });

    const lost = await eventsOf(answerOf([], { finish: "throws" }));

    expect(lost.at(-1)).toMatchObject({ type: "RUN_ERROR" });

    const failed = await eventsOf(
      answerOf([], { finish: finishOf({ status: "failed" }) }),
    );

    expect(failed.at(-1)).toMatchObject({ type: "RUN_ERROR" });
  });

  it("finishes a cancelled run even after an error chunk", async () => {
    const events = await eventsOf(
      answerOf([{ type: "error", errorText: "stopped" }], {
        finish: finishOf({ status: "cancelled" }),
      }),
    );

    expect(events.at(-1)).toMatchObject({
      type: "RUN_FINISHED",
      outcome: { type: "cancelled" },
    });
  });

  it("reports approvals as interrupts and the run's usage", async () => {
    const message = {
      id: "m1",
      role: "assistant",
      parts: [
        { type: "text", text: "hi" },
        {
          type: "tool-pay",
          toolCallId: "p1",
          state: "approval-requested",
          input: {},
          approval: { id: "ap1", requestReason: "Over the limit" },
        },
        {
          type: "tool-pay",
          toolCallId: "p2",
          state: "approval-requested",
          input: {},
          approval: { id: "ap2" },
        },
      ],
    } as unknown as UIMessage;

    const events = await eventsOf(
      answerOf([], {
        finish: finishOf({
          message,
          // SAFETY: the usage fields usageOf reads.
          usage: {
            inputTokens: 3,
            outputTokens: 4,
            totalTokens: 7,
            reasoningTokens: 1,
            cacheReadTokens: 2,
            cacheWriteTokens: 0,
          } as unknown as AssistantFinish["usage"],
        }),
      }),
    );

    expect(events.at(-1)).toMatchObject({
      type: "RUN_FINISHED",
      outcome: {
        type: "interrupt",
        interrupts: [
          { id: "ap1", message: "Over the limit", toolCallId: "p1" },
          { id: "ap2", toolCallId: "p2" },
        ],
      },
      usage: [{ model: "test-model", totalTokens: 7, cachedInputTokens: 2 }],
    });
  });
});
