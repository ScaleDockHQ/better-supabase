import type { UIMessageChunk } from "ai";

import { describe, expect, it, vi } from "vitest";

import type { AiChat } from "../../../src/blocks/ai-chat/index.ts";

import { aiChatTurnStore } from "../../../src/ai-sdk/workflow/index.ts";
import { AsyncResult, ok } from "../../../src/core/result.ts";

const api = vi.hoisted(() => ({ getRun: vi.fn() }));

vi.mock(import("workflow/api"), () => api as never);

vi.mock(
  import("@ai-sdk/workflow"),
  () =>
    ({
      createModelCallToUIChunkTransform: () =>
        new TransformStream({
          transform(part: { type?: string }, controller) {
            if (
              typeof part.type === "string" &&
              part.type.startsWith("data-")
            ) {
              throw new Error(`Unsupported stream part: ${part.type}`);
            }

            controller.enqueue(part);
          },
        }),
      async *normalizeUIMessageStreamParts(source: AsyncIterable<unknown>) {
        yield* source;
      },
    }) as never,
);

function readable(chunks: readonly unknown[]): ReadableStream {
  return new ReadableStream({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      controller.close();
    },
  });
}

function saved() {
  const calls: { message: { parts: unknown[]; metadata?: unknown } }[] = [];

  const chats = {
    messages: {
      saveAssistant: (call: (typeof calls)[number]) => {
        calls.push(call);

        return AsyncResult.from(async () =>
          ok({ messageId: "m1", parentId: "u1", created: true }),
        );
      },
    },
  };

  // SAFETY: the fake implements the one call the save step makes.
  return { chats: chats as unknown as AiChat, calls };
}

const input = {
  threadId: "c1",
  message: {
    id: "m1",
    role: "assistant" as const,
    parts: [{ type: "text" as const, text: "Hi", state: "done" as const }],
  },
  parentId: "u1",
  model: "openai/gpt-5",
  runId: "run1",
  status: "complete" as const,
  streams: { workflowRunId: "wrun", streamIds: ["s1"] },
};

describe("save step with the UI stream", () => {
  it("keeps data parts and message metadata", async () => {
    const chunks: UIMessageChunk[] = [
      { type: "start" },
      { type: "data-weather", id: "w", data: { c: 1 } },
      { type: "data-weather", id: "w", data: { c: 2 } },
      { type: "data-note", data: "gone", transient: true },
      { type: "message-metadata", messageMetadata: { model: "m" } },
      { type: "finish" },
    ];

    api.getRun.mockReturnValue({ getReadable: () => readable(chunks) });
    const { chats, calls } = saved();

    await aiChatTurnStore(chats).save(input);

    expect(calls[0]?.message.parts).toEqual([
      ...input.message.parts,
      { type: "data", name: "weather", id: "w", data: { c: 2 } },
    ]);

    expect(calls[0]?.message.metadata).toEqual({ model: "m" });
  });

  it("adds the text a failed pass streamed after its last finished step", async () => {
    const chunks: UIMessageChunk[] = [
      { type: "start" },
      { type: "start-step" },
      { type: "text-start", id: "t1" },
      { type: "text-delta", id: "t1", delta: "Hi" },
      { type: "text-end", id: "t1" },
      { type: "finish-step" },
      { type: "start-step" },
      { type: "reasoning-start", id: "r1" },
      { type: "reasoning-delta", id: "r1", delta: "Checking the " },
      { type: "reasoning-delta", id: "r1", delta: "file." },
      { type: "reasoning-end", id: "r1" },
      { type: "text-start", id: "t2" },
      { type: "text-delta", id: "t2", delta: "Half an " },
      { type: "text-delta", id: "t2", delta: "answer" },
    ];

    api.getRun.mockReturnValue({ getReadable: () => readable(chunks) });
    const { chats, calls } = saved();

    await aiChatTurnStore(chats).save({
      ...input,
      status: "error",
      partial: { streamId: "s1" },
    });

    // The finished step is in the message already; only what came after it
    // is added.
    expect(calls[0]?.message.parts).toEqual([
      ...input.message.parts,
      { type: "reasoning", text: "Checking the file.", state: "done" },
      { type: "text", text: "Half an answer", state: "done" },
    ]);
  });

  it("adds nothing for a pass whose stream ended with a finished step", async () => {
    const chunks: UIMessageChunk[] = [
      { type: "start" },
      { type: "start-step" },
      { type: "text-start", id: "t1" },
      { type: "text-delta", id: "t1", delta: "Hi" },
      { type: "text-end", id: "t1" },
      { type: "finish-step" },
      { type: "start-step" },
      { type: "text-start", id: "t2" },
      { type: "text-delta", id: "t2", delta: "" },
    ];

    api.getRun.mockReturnValue({ getReadable: () => readable(chunks) });
    const { chats, calls } = saved();

    await aiChatTurnStore(chats).save({
      ...input,
      status: "error",
      partial: { streamId: "s1" },
    });

    expect(calls[0]?.message.parts).toEqual(input.message.parts);
  });

  it("reads the unfinished text only from the pass that failed", async () => {
    const streams: Record<string, UIMessageChunk[]> = {
      s1: [
        { type: "start-step" },
        { type: "text-start", id: "t1" },
        { type: "text-delta", id: "t1", delta: "Earlier" },
      ],
      s2: [
        { type: "start-step" },
        { type: "text-start", id: "t1" },
        { type: "text-delta", id: "t1", delta: "Later" },
      ],
    };

    api.getRun.mockReturnValue({
      getReadable: ({ namespace }: { namespace: string }) =>
        readable(streams[namespace] ?? []),
    });
    const { chats, calls } = saved();

    await aiChatTurnStore(chats).save({
      ...input,
      status: "error",
      streams: { workflowRunId: "wrun", streamIds: ["s1", "s2"] },
      partial: { streamId: "s2" },
    });

    expect(calls[0]?.message.parts).toEqual([
      ...input.message.parts,
      { type: "text", text: "Later", state: "done" },
    ]);
  });

  it("surfaces stream read failures instead of silently saving a model-only message", async () => {
    api.getRun.mockImplementation(() => {
      throw new Error("no run");
    });

    const { chats, calls } = saved();

    await expect(aiChatTurnStore(chats).save(input)).rejects.toThrow("no run");
    expect(calls).toHaveLength(0);
  });
});
