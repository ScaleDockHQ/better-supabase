import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { ModelMessage } from "ai";

import { beforeEach, describe, expect, it, vi } from "vitest";

import type {
  TurnClaim,
  TurnSaveInput,
  TurnStore,
  TurnStreamExtras,
} from "../../../src/ai-sdk/turn-store.ts";
import type { TurnHook } from "../../../src/ai-sdk/workflow/turn-blocks.ts";
import type { DurableTurnInput } from "../../../src/ai-sdk/workflow/turn.ts";
import type { AiChat, AiMessage } from "../../../src/blocks/ai-chat/index.ts";

import {
  aiChatTurnStore,
  durableChat,
  durableTurn,
  EMPTY_STREAM_EXTRAS,
  runDurableStep,
} from "../../../src/ai-sdk/workflow/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import { StatsRecorder } from "../../../src/core/stats.ts";
import {
  DB_CALLS_HEADER,
  formatDbStats,
} from "../../../src/server/entries/timing.ts";
import { redisStreamStore } from "../../../src/streams/redis/index.ts";
import { expectDbBudget } from "../../../src/testing/budget.ts";
import { fakeRedis } from "../../streams/fakes.ts";
import { record } from "../chat/fakes.ts";

const { getRun, start } = vi.hoisted(() => ({
  getRun: vi.fn(),
  start: vi.fn(),
}));

vi.mock(
  import("workflow/api"),
  () => ({ getRun, resumeHook: vi.fn(), start }) as never,
);

function idleHook<T>(): TurnHook<T> {
  const pending = new Promise<T>(() => {});
  const nextPending = new Promise<IteratorResult<T>>(() => {});

  return Object.assign(pending, {
    [Symbol.asyncIterator]: () => ({ next: () => nextPending }),
    getConflict: () => Promise.resolve(null),
  });
}

const baseInput = (over: Partial<DurableTurnInput> = {}): DurableTurnInput => ({
  chatId: "c1",
  organizationId: "o1",
  userId: "u1",
  model: "openai/gpt-5",
  messageId: "m1",
  parentId: "u0",
  runId: "r1",
  streamId: "s1",
  messages: [{ role: "user", content: "Hi" }],
  providerOptions: { gateway: {} },
  ...over,
});

function meteredAiChat(
  stats: StatsRecorder,
  options: { readonly batchSupported?: boolean } = {},
) {
  const calls: string[] = [];

  const track = <T>(name: string, value: T) => {
    calls.push(name);
    const end = stats.begin(name);

    return AsyncResult.from(async () => {
      end();

      return ok(value);
    });
  };

  const chats = {
    runs: {
      claim: () =>
        track("claim_ai_chat_stream()", {
          claimed: true,
          streamId: "s1",
          runId: "r1",
        }),
      release: () => track("release_ai_chat_stream()", true),
    },
    messages: {
      saveAssistant: () =>
        track("upsert_ai_assistant_message()", {
          messageId: "m1",
          parentId: "u0",
          created: true,
        }),
    },
    approvals: {
      request: () => track("record_ai_tool_approval()", { approvalId: "a" }),
      requestAll: () => {
        if (options.batchSupported === false) {
          calls.push("record_ai_tool_approvals():not_found");

          return AsyncResult.from(async () =>
            err(dbError("not_found", "missing rpc")),
          );
        }

        return track("record_ai_tool_approvals()", []);
      },
      list: () => track("get_ai_tool_approvals()", []),
      decide: () => track("decide_ai_tool_approval()", {}),
    },
  } as unknown as AiChat;

  return { chats, calls };
}

describe("durableTurn DB budget, batch approvals, custom store and cursor extras", () => {
  beforeEach(() => {
    getRun.mockReset();
    start.mockReset();
  });

  it("cuts DB calls with alreadyClaimed and batched record_ai_tool_approvals", async () => {
    const stats = new StatsRecorder();
    const { chats, calls } = meteredAiChat(stats);

    const approvalMessages: ModelMessage[] = [
      { role: "user", content: "Run 3 tools" },
      {
        role: "assistant",
        content: [
          { type: "tool-call", toolCallId: "tc1", toolName: "send", input: {} },
          {
            type: "tool-approval-request",
            approvalId: "ap1",
            toolCallId: "tc1",
          },
          { type: "tool-call", toolCallId: "tc2", toolName: "send", input: {} },
          {
            type: "tool-approval-request",
            approvalId: "ap2",
            toolCallId: "tc2",
          },
          { type: "tool-call", toolCallId: "tc3", toolName: "send", input: {} },
          {
            type: "tool-approval-request",
            approvalId: "ap3",
            toolCallId: "tc3",
          },
        ],
      },
    ];

    const result = await durableTurn(baseInput({ alreadyClaimed: true }), {
      runId: "wrun1",
      createHook: () => idleHook(),
      sleep: () => Promise.resolve(),
      step: (name, stepInput) => runDurableStep(chats, name, stepInput),
      getWritable: () => new WritableStream<ModelCallStreamPart>(),
      skipStreamRead: true,
      approvalTimeoutMs: 1,
      agent: async () => ({ messages: approvalMessages, steps: [] }),
    });

    expect(result.status).toBe("cancelled");
    expect(calls).not.toContain("claim_ai_chat_stream()");
    expect(calls).toContain("record_ai_tool_approvals()");
    expect(calls).not.toContain("record_ai_tool_approval()");

    // For the settle phase alone: save (1) + batched requestAll (1) + release (1) = 3 calls
    // (previously claim (1) + save (1) + 3x request (3) + release (1) = 6 calls).
    // Including the timeout expire check + final aborted save: 6 total calls.
    const metered = new Response(null, {
      headers: { [DB_CALLS_HEADER]: formatDbStats(stats.snapshot()) },
    });

    expectDbBudget(metered, { maxCalls: 6, maxWaves: 6 });
  });

  it("completes a single-segment alreadyClaimed turn in 2 DB calls and 0 World stream reads", async () => {
    const stats = new StatsRecorder();
    const { chats, calls } = meteredAiChat(stats);

    const result = await durableTurn(baseInput({ alreadyClaimed: true }), {
      runId: "wrun1",
      createHook: () => idleHook(),
      sleep: () => Promise.resolve(),
      step: (name, stepInput) => runDurableStep(chats, name, stepInput),
      getWritable: () => new WritableStream<ModelCallStreamPart>(),
      skipStreamRead: true,
      agent: async ({ messages }) => ({
        messages: [...messages, { role: "assistant", content: "Done." }],
        steps: [],
      }),
    });

    expect(result).toEqual({
      status: "completed",
      messageId: "m1",
      segments: 1,
      owned: true,
    });
    expect(calls).toEqual([
      "upsert_ai_assistant_message()",
      "release_ai_chat_stream()",
    ]);
    expect(getRun).not.toHaveBeenCalled();

    const metered = new Response(null, {
      headers: { [DB_CALLS_HEADER]: formatDbStats(stats.snapshot()) },
    });

    // 2 calls (save + release), down from 3 calls (claim + save + release).
    expectDbBudget(metered, { maxCalls: 2, maxWaves: 2 });
  });

  it("falls back to single-item approval recording on older v11 databases without record_ai_tool_approvals", async () => {
    const stats = new StatsRecorder();
    const { chats, calls } = meteredAiChat(stats, { batchSupported: false });

    await aiChatTurnStore(chats).requestApprovals({
      threadId: "c1",
      messageId: "m1",
      runId: "r1",
      requests: [
        { approvalId: "a1", toolCallId: "tc1", toolName: "send", input: {} },
        { approvalId: "a2", toolCallId: "tc2", toolName: "send", input: {} },
      ],
    });

    expect(calls).toEqual([
      "record_ai_tool_approvals():not_found",
      "record_ai_tool_approval()",
      "record_ai_tool_approval()",
    ]);
  });

  it("accepts a custom TurnStore directly with formatMessage and skips double-claiming", async () => {
    interface CustomMessage {
      readonly customId: string;
      readonly text: string;
    }

    const saved: TurnSaveInput<CustomMessage>[] = [];
    const claimed = vi.fn<() => Promise<TurnClaim>>();

    const store: TurnStore<CustomMessage> = {
      apiVersion: 1,
      claim: claimed,
      save: async (input) => {
        saved.push(input);
      },
      requestApprovals: async () => {},
      decisions: async () => [],
      expireApprovals: async () => [],
      release: async () => {},
    };

    const result = await durableTurn(baseInput(), {
      runId: "wrun1",
      createHook: () => idleHook(),
      sleep: () => Promise.resolve(),
      store,
      alreadyClaimed: true,
      skipStreamRead: true,
      formatMessage: (canonical: AiMessage): CustomMessage => ({
        customId: canonical.id,
        text: canonical.parts
          .filter((part) => part.type === "text")
          .map((part) => part.text)
          .join(""),
      }),
      getWritable: () => new WritableStream<ModelCallStreamPart>(),
      agent: async ({ messages }) => ({
        messages: [
          ...messages,
          { role: "assistant", content: "Hello custom!" },
        ],
        steps: [],
      }),
    });

    expect(result.status).toBe("completed");
    expect(claimed).not.toHaveBeenCalled();
    expect(saved).toHaveLength(1);
    expect(saved[0]?.message).toEqual({
      customId: "m1",
      text: "Hello custom!",
    });
    expect(saved[0]?.streams).toBeUndefined();
  });

  it("passes pre-collected extras from collectExtras to save without passing streams", async () => {
    const saved: TurnSaveInput<AiMessage>[] = [];

    const store: TurnStore<AiMessage> = {
      apiVersion: 1,
      claim: async () => ({ claimed: true, streamId: "s1", runId: "r1" }),
      save: async (input) => {
        saved.push(input);
      },
      requestApprovals: async () => {},
      decisions: async () => [],
      expireApprovals: async () => [],
      release: async () => {},
    };

    const collectedExtras: TurnStreamExtras = {
      data: [{ type: "data", name: "badge", id: "b1", data: { ok: true } }],
      metadata: { stage: "final" },
      unfinished: [],
    };

    const collectExtras = vi.fn(async () => ({
      nextIndex: 4,
      extras: collectedExtras,
    }));

    await durableTurn(baseInput({ alreadyClaimed: true }), {
      runId: "wrun1",
      createHook: () => idleHook(),
      sleep: () => Promise.resolve(),
      store,
      collectExtras,
      getWritable: () => new WritableStream<ModelCallStreamPart>(),
      agent: async ({ messages }) => ({
        messages: [...messages, { role: "assistant", content: "Done." }],
        steps: [],
      }),
    });

    expect(collectExtras).toHaveBeenCalledWith({
      workflowRunId: "wrun1",
      streamId: "s1",
      cursor: 0,
      previous: EMPTY_STREAM_EXTRAS,
      partial: false,
    });
    expect(saved[0]?.streams).toBeUndefined();
    expect(saved[0]?.extras).toEqual(collectedExtras);
    expect(getRun).not.toHaveBeenCalled();
  });

  it("merges pre-collected extras in aiChatTurnStore.save without calling getRun", async () => {
    const savedMessages: AiMessage[] = [];

    const chats = {
      messages: {
        saveAssistant: ({ message }: { message: AiMessage }) => {
          savedMessages.push(message);

          return AsyncResult.ok({
            messageId: message.id,
            parentId: "u0",
            created: true,
          });
        },
      },
    } as unknown as AiChat;

    await aiChatTurnStore(chats).save({
      threadId: "c1",
      message: {
        id: "m1",
        role: "assistant",
        parts: [{ type: "text", text: "Answer" }],
      },
      parentId: "u0",
      status: "complete",
      extras: {
        data: [{ type: "data", name: "citation", id: "c1", data: { n: 1 } }],
        metadata: { cached: true },
        unfinished: [],
      },
    });

    expect(getRun).not.toHaveBeenCalled();
    expect(savedMessages[0]?.parts).toEqual([
      { type: "text", text: "Answer" },
      { type: "data", name: "citation", id: "c1", data: { n: 1 } },
    ]);
    expect(savedMessages[0]?.metadata).toEqual({ cached: true });
  });

  it("forwards alreadyClaimed from durableChat options into DurableTurnInput", async () => {
    const { client } = fakeRedis();
    const streams = redisStreamStore({ client });
    const workflow = vi.fn(async () => undefined);

    start.mockResolvedValue({ runId: "wrun1" });
    getRun.mockReturnValue({
      getReadable: () =>
        new ReadableStream({
          start(controller) {
            controller.close();
          },
        }),
    });

    const chat = durableChat({
      assistant: {
        prepare: async () => ({
          chat: record("c1"),
          streamId: "s1",
          runId: "r1",
          messageId: "m1",
          model: "openai/gpt-5",
          parentId: "u0",
          uiMessages: [],
          messages: [{ role: "user", content: "Hi" }],
          providerOptions: { gateway: {} },
        }),
      },
      workflow,
      streams,
      alreadyClaimed: true,
    });

    const response = await chat.respond(
      new Request("https://app.test/api/chat", {
        method: "POST",
        body: JSON.stringify({ id: "c1" }),
      }),
      { chats: {} as AiChat, userId: "u1", organizationId: "o1" },
    );

    expect(response.status).toBe(200);
    expect(start).toHaveBeenCalledWith(
      workflow,
      [
        expect.objectContaining({
          alreadyClaimed: true,
          runId: "r1",
          streamId: "s1",
        }),
      ],
      expect.anything(),
    );
  });
});
