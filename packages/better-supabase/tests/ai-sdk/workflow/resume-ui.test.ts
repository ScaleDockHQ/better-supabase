import type { UIMessageChunk } from "ai";

import { afterEach, describe, expect, it, vi } from "vitest";

import {
  resumeUIStreamResponse,
  WORKFLOW_RUN_ID_HEADER,
} from "../../../src/ai-sdk/workflow/index.ts";
import { STREAM_TAIL_INDEX_HEADER } from "../../../src/workflow-sdk/runs.ts";

const api = vi.hoisted(() => ({
  start: vi.fn(),
  getRun: vi.fn(),
  resumeHook: vi.fn(),
  uiStarts: [] as (number | undefined)[],
  namespaces: [] as (string | undefined)[],
}));

vi.mock(import("workflow/api"), () => api as never);

vi.mock(
  import("@ai-sdk/workflow"),
  () =>
    ({
      createModelCallToUIChunkTransform: (options?: {
        uiStartIndex?: number;
      }) => {
        api.uiStarts.push(options?.uiStartIndex);

        return new TransformStream();
      },
      async *normalizeUIMessageStreamParts(source: AsyncIterable<unknown>) {
        yield* source;
      },
    }) as never,
);

const CHUNKS: UIMessageChunk[] = [
  { type: "start" },
  { type: "text-start", id: "t" },
  { type: "text-delta", id: "t", delta: "Hi" },
  { type: "text-end", id: "t" },
  { type: "finish" },
];

function readable(chunks: readonly unknown[] = CHUNKS): ReadableStream {
  return new ReadableStream({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      controller.close();
    },
  });
}

function world(tail: number): void {
  api.getRun.mockReturnValue({
    getReadable: (options?: { namespace?: string }) => {
      api.namespaces.push(options?.namespace);

      return Object.assign(readable(), { getTailIndex: async () => tail });
    },
  });
}

afterEach(() => {
  api.getRun.mockReset();
  api.uiStarts.length = 0;
  api.namespaces.length = 0;
});

describe("resumeUIStreamResponse", () => {
  it("answers an SSE UI message stream from a UI chunk position", async () => {
    world(4);

    const response = await resumeUIStreamResponse("wrun", {
      namespace: "s1",
      startIndex: 2,
      messageId: "m1",
    });

    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("text/event-stream");
    expect(response.headers.get(WORKFLOW_RUN_ID_HEADER)).toBe("wrun");
    // Five raw parts make five UI chunks through the mocked transform.
    expect(response.headers.get(STREAM_TAIL_INDEX_HEADER)).toBe("4");
    expect(api.uiStarts).toContain(2);
    expect(api.namespaces).toContain("s1");

    const body = await response.text();

    expect(body).toContain('"messageId":"m1"');
    expect(body).toContain('"delta":"Hi"');
  });

  it("counts a negative startIndex back from the newest UI chunk", async () => {
    world(4);

    const response = await resumeUIStreamResponse("wrun", { startIndex: -2 });

    expect(api.uiStarts).toContain(3);
    await response.text();
  });

  it("answers a missing run with the status the caller chooses", async () => {
    api.getRun.mockImplementation(() => {
      throw new Error("no run");
    });

    expect((await resumeUIStreamResponse("gone")).status).toBe(204);
    expect(
      (await resumeUIStreamResponse("gone", { missingStatus: 404 })).status,
    ).toBe(404);
  });
});
