import type { ModelCallStreamPart } from "@ai-sdk/workflow";

import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  collectExtrasFromParts,
  collectStreamSnapshot,
  EMPTY_STREAM_EXTRAS,
  readStreamFromCursor,
} from "../../../src/ai-sdk/workflow/stream-snapshot.ts";

const { getRun } = vi.hoisted(() => ({ getRun: vi.fn() }));

vi.mock(import("workflow/api"), () => ({ getRun }) as never);

function streamOf(
  parts: readonly ModelCallStreamPart[],
  options: { readonly tailIndex?: number } = {},
): ReadableStream<ModelCallStreamPart> & {
  getTailIndex?: () => Promise<number>;
} {
  const stream = new ReadableStream<ModelCallStreamPart>({
    start(controller) {
      for (const part of parts) {
        controller.enqueue(part);
      }

      controller.close();
    },
  }) as ReadableStream<ModelCallStreamPart> & {
    getTailIndex?: () => Promise<number>;
  };

  if (options.tailIndex !== undefined) {
    stream.getTailIndex = () => Promise.resolve(options.tailIndex!);
  }

  return stream;
}

const dataPart = (
  name: string,
  id: string,
  value: unknown,
): ModelCallStreamPart =>
  ({ type: `data-${name}`, id, data: value }) as unknown as ModelCallStreamPart;

const metaPart = (metadata: Record<string, unknown>): ModelCallStreamPart =>
  ({
    type: "message-metadata",
    messageMetadata: metadata,
  }) as unknown as ModelCallStreamPart;

describe("stream-snapshot helpers", () => {
  beforeEach(() => {
    getRun.mockReset();
  });

  it("reads only from startIndex and advances nextIndex", async () => {
    const allParts: ModelCallStreamPart[] = [
      dataPart("status", "s1", { step: 1 }),
      dataPart("status", "s2", { step: 2 }),
      metaPart({ model: "openai/gpt-5" }),
    ];

    const calls: { namespace?: string; startIndex?: number }[] = [];

    getRun.mockReturnValue({
      getReadable: (opts: { namespace?: string; startIndex?: number } = {}) => {
        calls.push(opts);

        return streamOf(allParts.slice(opts.startIndex ?? 0));
      },
    });

    const first = await readStreamFromCursor("wrun1", {
      namespace: "seg1",
      startIndex: 0,
    });

    expect(first.parts).toHaveLength(3);
    expect(first.nextIndex).toBe(3);
    expect(first.tailIndex).toBe(2);

    const second = await readStreamFromCursor("wrun1", {
      namespace: "seg1",
      startIndex: first.nextIndex,
    });

    expect(second.parts).toEqual([]);
    expect(second.nextIndex).toBe(3);
    expect(calls).toEqual([
      { namespace: "seg1" },
      { namespace: "seg1", startIndex: 3 },
    ]);
  });

  it("respects uptoTail when reading a live stream snapshot", async () => {
    const parts: ModelCallStreamPart[] = [
      dataPart("status", "s1", { step: 1 }),
      dataPart("status", "s2", { step: 2 }),
      dataPart("status", "s3", { step: 3 }),
    ];

    getRun.mockReturnValue({
      getReadable: (opts: { startIndex?: number } = {}) =>
        streamOf(parts.slice(opts.startIndex ?? 0), { tailIndex: 1 }),
    });

    const read = await readStreamFromCursor("wrun1", {
      namespace: "seg1",
      startIndex: 0,
      uptoTail: true,
    });

    expect(read.parts).toHaveLength(2);
    expect(read.nextIndex).toBe(2);
    expect(read.tailIndex).toBe(1);
  });

  it("extracts extras in memory and accumulates across segments without rereading index 0", async () => {
    const seg1Parts: ModelCallStreamPart[] = [
      dataPart("progress", "p1", { pct: 50 }),
      metaPart({ source: "seg1" }),
    ];

    const seg2Parts: ModelCallStreamPart[] = [
      dataPart("progress", "p1", { pct: 100 }),
      metaPart({ done: true }),
    ];

    const fromMemory = await collectExtrasFromParts(seg1Parts);

    expect(fromMemory).toEqual({
      data: [{ type: "data", name: "progress", id: "p1", data: { pct: 50 } }],
      metadata: { source: "seg1" },
      unfinished: [],
    });

    const readLog: { namespace?: string; startIndex?: number }[] = [];

    getRun.mockReturnValue({
      getReadable: (opts: { namespace?: string; startIndex?: number } = {}) => {
        readLog.push(opts);
        const backing = opts.namespace === "seg1" ? seg1Parts : seg2Parts;

        return streamOf(backing.slice(opts.startIndex ?? 0));
      },
    });

    const snap1 = await collectStreamSnapshot("wrun1", {
      namespace: "seg1",
      cursor: 0,
      previous: EMPTY_STREAM_EXTRAS,
    });

    const snap2 = await collectStreamSnapshot("wrun1", {
      namespace: "seg2",
      cursor: 0,
      previous: snap1.extras,
    });

    expect(readLog).toEqual([{ namespace: "seg1" }, { namespace: "seg2" }]);
    expect(snap2.extras).toEqual({
      data: [{ type: "data", name: "progress", id: "p1", data: { pct: 100 } }],
      metadata: { source: "seg1", done: true },
      unfinished: [],
    });
  });
});
