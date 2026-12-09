import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessage, UIMessageChunk } from "ai";

import { createModelCallToUIChunkTransform } from "@ai-sdk/workflow";
import { readUIMessageStream } from "ai";
import { afterEach, describe, expect, it, vi } from "vitest";

import { resumeUIStreamResponse } from "../../../src/ai-sdk/workflow/index.ts";

// Only the World is faked: the chunks go through the installed AI SDK's own
// transform, normalizer and client-side reader.
const api = vi.hoisted(() => ({
  start: vi.fn(),
  getRun: vi.fn(),
  resumeHook: vi.fn(),
}));

vi.mock(import("workflow/api"), () => api as never);

const FINISH = {
  type: "finish",
  finishReason: "stop",
  totalUsage: { inputTokens: 1, outputTokens: 1, totalTokens: 2 },
} as unknown as ModelCallStreamPart;

/** A recorded run: one text part over three deltas. */
const TEXT = [
  { type: "text-start", id: "t1" },
  { type: "text-delta", id: "t1", text: "Hel" },
  { type: "text-delta", id: "t1", text: "lo, " },
  { type: "text-delta", id: "t1", text: "world" },
  { type: "text-end", id: "t1" },
  FINISH,
] as unknown as readonly ModelCallStreamPart[];

/** A recorded run with reasoning, a tool call and its result, then text. */
const TOOLS = [
  { type: "reasoning-start", id: "r1" },
  { type: "reasoning-delta", id: "r1", text: "Look it " },
  { type: "reasoning-delta", id: "r1", text: "up." },
  { type: "reasoning-end", id: "r1" },
  { type: "tool-input-start", id: "c1", toolName: "lookup" },
  { type: "tool-input-delta", id: "c1", delta: '{"q":' },
  { type: "tool-input-delta", id: "c1", delta: '"x"}' },
  { type: "tool-input-end", id: "c1" },
  {
    type: "tool-call",
    toolCallId: "c1",
    toolName: "lookup",
    input: { q: "x" },
  },
  {
    type: "tool-result",
    toolCallId: "c1",
    toolName: "lookup",
    input: { q: "x" },
    output: { found: true },
  },
  { type: "text-start", id: "t1" },
  { type: "text-delta", id: "t1", text: "Found " },
  { type: "text-delta", id: "t1", text: "it." },
  { type: "text-end", id: "t1" },
  FINISH,
] as unknown as readonly ModelCallStreamPart[];

function world(parts: readonly ModelCallStreamPart[], tail: number): void {
  api.getRun.mockReturnValue({
    getReadable: () =>
      Object.assign(
        new ReadableStream<ModelCallStreamPart>({
          start(controller) {
            for (const part of parts) {
              controller.enqueue(part);
            }

            controller.close();
          },
        }),
        { getTailIndex: async () => tail },
      ),
  });
}

/** What the live stream sent: every UI chunk the AI SDK's transform makes. */
async function uninterrupted(
  parts: readonly ModelCallStreamPart[],
): Promise<UIMessageChunk[]> {
  const chunks: UIMessageChunk[] = [];

  const stream = new ReadableStream<ModelCallStreamPart>({
    start(controller) {
      for (const part of parts) {
        controller.enqueue(part);
      }

      controller.close();
    },
  }).pipeThrough(createModelCallToUIChunkTransform());

  for await (const chunk of stream) {
    chunks.push(chunk.type === "start" ? { ...chunk, messageId: "m1" } : chunk);
  }

  return chunks;
}

/** The UI chunks of an SSE response body, without comments and `[DONE]`. */
async function chunksIn(response: Response): Promise<UIMessageChunk[]> {
  const body = await response.text();

  return body
    .split("\n\n")
    .filter((event) => event.startsWith("data: {"))
    .map((event) => JSON.parse(event.slice("data: ".length)) as UIMessageChunk);
}

/** The message the AI SDK's client-side reader builds from the chunks. */
async function applied(
  chunks: readonly UIMessageChunk[],
): Promise<{ message: UIMessage | undefined; errors: unknown[] }> {
  const errors: unknown[] = [];
  let message: UIMessage | undefined;

  const stream = new ReadableStream<UIMessageChunk>({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      controller.close();
    },
  });

  for await (const snapshot of readUIMessageStream({
    stream,
    onError: (error) => errors.push(error),
  })) {
    message = snapshot;
  }

  return { message, errors };
}

afterEach(() => {
  api.getRun.mockReset();
});

describe.each([
  ["text", TEXT],
  ["reasoning and a tool call", TOOLS],
])("resuming a recorded run with %s at every index", (_, parts) => {
  it("sends exactly the chunks from the index, and the reader builds the same message", async () => {
    const full = await uninterrupted(parts);
    const whole = await applied(full);

    expect(whole.errors).toEqual([]);
    expect(whole.message?.parts.length).toBeGreaterThan(0);

    for (let index = 0; index <= full.length; index += 1) {
      world(parts, full.length - 1);

      const resumed = await chunksIn(
        await resumeUIStreamResponse("wrun", {
          startIndex: index,
          messageId: "m1",
        }),
      );

      // Past the last chunk the response closes the stream with `finish`.
      expect(resumed).toEqual(
        index === full.length ? [{ type: "finish" }] : full.slice(index),
      );

      const result = await applied([...full.slice(0, index), ...resumed]);

      expect(result.errors).toEqual([]);
      expect(result.message).toEqual(whole.message);
    }
  });
});

describe("a run's error through onError", () => {
  const failing = [
    { type: "text-start", id: "t1" },
    { type: "text-delta", id: "t1", text: "Hi" },
    { type: "error", error: new Error("connection to db-7 refused") },
  ] as unknown as readonly ModelCallStreamPart[];

  it("receives the error the run wrote, and the client gets what it returns", async () => {
    world(failing, 4);

    const seen: unknown[] = [];

    const chunks = await chunksIn(
      await resumeUIStreamResponse("wrun", {
        onError: (error) => {
          seen.push(error);

          return "The answer failed. Try again.";
        },
      }),
    );

    expect(seen).toHaveLength(1);
    expect(seen[0]).toBeInstanceOf(Error);
    expect((seen[0] as Error).message).toBe("connection to db-7 refused");
    expect(chunks).toContainEqual({
      type: "error",
      errorText: "The answer failed. Try again.",
    });
    expect(JSON.stringify(chunks)).not.toContain("db-7");

    const { errors } = await applied(chunks);

    expect((errors[0] as Error).message).toBe("The answer failed. Try again.");
  });

  it("masks the run's error without onError", async () => {
    world(failing, 4);

    const chunks = await chunksIn(await resumeUIStreamResponse("wrun"));

    expect(chunks).toContainEqual({
      type: "error",
      errorText: "An error occurred.",
    });
    expect(JSON.stringify(chunks)).not.toContain("db-7");
  });
});

describe("a tool's error and an invalid tool call", () => {
  const failing = [
    {
      type: "tool-call",
      toolCallId: "c1",
      toolName: "lookup",
      input: { q: "x" },
    },
    {
      type: "tool-error",
      toolCallId: "c1",
      toolName: "lookup",
      input: { q: "x" },
      error: new Error("row 42 of tenant acme is locked"),
    },
    {
      type: "tool-call",
      toolCallId: "c2",
      toolName: "lookup",
      input: "{",
      invalid: true,
      error: new Error("input for tenant acme isn't JSON"),
    },
    FINISH,
  ] as unknown as readonly ModelCallStreamPart[];

  const errorTexts = (chunks: readonly UIMessageChunk[]): unknown[] =>
    chunks
      .filter((chunk) => "errorText" in chunk)
      .map((chunk) => [chunk.type, (chunk as { errorText: string }).errorText]);

  it("sends the text onError returns, calling it once per error", async () => {
    world(failing, failing.length - 1);

    const seen: unknown[] = [];

    const chunks = await chunksIn(
      await resumeUIStreamResponse("wrun", {
        onError: (error) => {
          seen.push(error);

          return `failed ${seen.length}`;
        },
      }),
    );

    expect(seen.map((error) => (error as Error).message)).toEqual([
      "row 42 of tenant acme is locked",
      "input for tenant acme isn't JSON",
    ]);
    expect(errorTexts(chunks)).toEqual([
      ["tool-output-error", "failed 1"],
      ["tool-input-error", "failed 2"],
    ]);
    expect(JSON.stringify(chunks)).not.toContain("acme");
  });

  it("masks both without onError", async () => {
    world(failing, failing.length - 1);

    const chunks = await chunksIn(await resumeUIStreamResponse("wrun"));

    expect(errorTexts(chunks)).toEqual([
      ["tool-output-error", "An error occurred."],
      ["tool-input-error", "An error occurred."],
    ]);
    expect(JSON.stringify(chunks)).not.toContain("acme");
  });
});

describe("the tail header of a run that is still writing", () => {
  // Three of the recorded parts are written; the run hasn't ended its stream.
  const written = 3;

  it("is the index of the newest chunk the live stream has sent", async () => {
    world(TEXT, written - 1);

    // What a client reading the live stream holds: `start`, `start-step`,
    // then the chunks of the written parts.
    const live = (await uninterrupted(TEXT.slice(0, written))).slice(0, -2);

    const response = await resumeUIStreamResponse("wrun", {
      startIndex: -1,
      messageId: "m1",
    });

    expect(response.headers.get("x-workflow-stream-tail-index")).toBe(
      String(live.length - 1),
    );

    // `-1` resumes from the newest chunk the client holds, not past it.
    const full = await uninterrupted(TEXT);

    expect(await chunksIn(response)).toEqual(full.slice(live.length - 1));
  });
});

describe("resuming from the tail header while the run writes", () => {
  it("neither repeats nor skips a chunk, at every point the run reached", async () => {
    const full = await uninterrupted(TEXT);
    const whole = await applied(full);

    for (let written = 1; written < TEXT.length; written += 1) {
      world(TEXT.slice(0, written), written - 1);

      const opened = await resumeUIStreamResponse("wrun", { messageId: "m1" });
      const tail = Number(opened.headers.get("x-workflow-stream-tail-index"));

      // The client read up to the header's chunk while the run was writing.
      const held = (await chunksIn(opened)).slice(0, tail + 1);

      // The run finished; the client resumes after the chunk it holds.
      world(TEXT, TEXT.length - 1);

      const resumed = await chunksIn(
        await resumeUIStreamResponse("wrun", {
          startIndex: tail + 1,
          messageId: "m1",
        }),
      );

      expect([...held, ...resumed]).toEqual(full);
      expect((await applied([...held, ...resumed])).message).toEqual(
        whole.message,
      );
    }
  });
});
