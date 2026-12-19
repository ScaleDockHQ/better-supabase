import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessageChunk } from "ai";

import { toUIMessageChunk } from "ai";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  preFlushUIChunkCount,
  preFlushUIChunks,
  resumeUIStreamResponse,
} from "../../../src/ai-sdk/workflow/index.ts";

// From @ai-sdk/workflow 2.0.123 the transform hands its options to ai's
// `toUIMessageChunk` for these parts, so this file records what reaches the
// installed transform and runs those parts through ai's own `toUIMessageChunk`
// with the same options.
// One entry per transform: the options it got and the parts it read.
const seen = vi.hoisted(() => ({
  calls: [] as { options: unknown; parts: unknown[] }[],
}));

vi.mock(import("@ai-sdk/workflow"), async (importOriginal) => {
  const actual = await importOriginal();

  return {
    ...actual,
    createModelCallToUIChunkTransform: (options) => {
      const call = { options, parts: [] as unknown[] };

      seen.calls.push(call);

      const recorder = new TransformStream<
        ModelCallStreamPart,
        ModelCallStreamPart
      >({
        transform(part, controller) {
          call.parts.push(part);
          controller.enqueue(part);
        },
      });

      return {
        writable: recorder.writable,
        readable: recorder.readable.pipeThrough(
          actual.createModelCallToUIChunkTransform(options),
        ),
      };
    },
  };
});

const api = vi.hoisted(() => ({
  start: vi.fn(),
  getRun: vi.fn(),
  resumeHook: vi.fn(),
}));

vi.mock(import("workflow/api"), () => api as never);

const FAILING = [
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
  { type: "error", error: new Error("connection to db-7 refused") },
] as unknown as readonly ModelCallStreamPart[];

function world(parts: readonly ModelCallStreamPart[]): void {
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
        { getTailIndex: async () => parts.length - 1 },
      ),
  });
}

/**
 * The transform that made the response: the one with `onError`. The tail
 * header's count runs its own, with `sendSources` only.
 */
function responding(): { options: unknown; parts: unknown[] } {
  const call = seen.calls.find(
    (entry) =>
      typeof entry.options === "object" &&
      entry.options !== null &&
      "onError" in entry.options,
  );

  if (call === undefined) {
    throw new Error("no transform got onError");
  }

  return call;
}

/** The error texts ai's `toUIMessageChunk` makes of the response's parts. */
function textsWith(options: unknown): unknown[] {
  return responding()
    .parts.map((part) =>
      toUIMessageChunk(
        part as Parameters<typeof toUIMessageChunk>[0],
        options as Parameters<typeof toUIMessageChunk>[1],
      ),
    )
    .filter(
      (chunk): chunk is UIMessageChunk =>
        chunk !== undefined && "errorText" in chunk,
    )
    .map((chunk) => (chunk as { errorText: string }).errorText);
}

afterEach(() => {
  api.getRun.mockReset();
  seen.calls.length = 0;
});

describe("the options the transform gets", () => {
  it("keep the caller's text where @ai-sdk/workflow 2.0.123 would mask it", async () => {
    world(FAILING);

    const response = await resumeUIStreamResponse("wrun", {
      onError: (error) =>
        (error as Error).message.startsWith("connection")
          ? "The answer failed."
          : "The tool failed.",
    });

    await response.text();

    const { options } = responding();

    expect(options).toMatchObject({ onError: expect.any(Function) });
    expect(textsWith(options)).toEqual([
      "The tool failed.",
      "The tool failed.",
      "The answer failed.",
    ]);
    // Without the option, the AI SDK's default masks the caller's text.
    expect(textsWith({})).toContain("An error occurred.");
  });

  it("mask every error without onError", async () => {
    world(FAILING);

    await (await resumeUIStreamResponse("wrun")).text();

    expect(textsWith(responding().options)).toEqual([
      "An error occurred.",
      "An error occurred.",
      "An error occurred.",
    ]);
  });

  it("computes preFlushUIChunks and preFlushUIChunkCount for empty and error-bearing parts", async () => {
    expect(await preFlushUIChunks([])).toEqual([]);
    expect(await preFlushUIChunkCount([])).toBe(0);

    const masked = await preFlushUIChunks(FAILING, { sendSources: false });

    expect(masked.length).toBeGreaterThan(0);

    const count = await preFlushUIChunkCount(FAILING, { onError: String });

    expect(count).toBe(masked.length);
  });
});
