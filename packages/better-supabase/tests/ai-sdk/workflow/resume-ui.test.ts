import type { UIMessage, UIMessageChunk } from "ai";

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

        let seen = 0;

        return new TransformStream({
          transform(chunk, controller) {
            seen += 1;

            if (seen > (options?.uiStartIndex ?? 0)) {
              controller.enqueue(chunk);
            }
          },
        });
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

function world(
  tail: number,
  source: () => ReadableStream = () => readable(),
): void {
  api.getRun.mockReturnValue({
    getReadable: (options?: { namespace?: string }) => {
      api.namespaces.push(options?.namespace);

      return Object.assign(source(), { getTailIndex: async () => tail });
    },
  });
}

/** The UI chunks of an SSE response body, without comments and `[DONE]`. */
async function chunksIn(response: Response): Promise<UIMessageChunk[]> {
  const body = await response.text();

  return body
    .split("\n\n")
    .filter((event) => event.startsWith("data: {"))
    .map((event) => JSON.parse(event.slice("data: ".length)) as UIMessageChunk);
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

    expect(body).toContain('"delta":"Hi"');
    expect(body).not.toContain('"type":"start"');
  });

  it("sets the message id and the message metadata on start and finish", async () => {
    world(4);

    const response = await resumeUIStreamResponse<
      UIMessage<{ runId: string; part?: string }>
    >("wrun", {
      messageId: "m1",
      messageMetadata: ({ part }) =>
        part.type === "start" || part.type === "finish"
          ? { runId: "r1", part: part.type }
          : part.type === "text-end"
            ? { runId: "r1" }
            : undefined,
    });

    expect(await chunksIn(response)).toEqual([
      {
        type: "start",
        messageId: "m1",
        messageMetadata: { runId: "r1", part: "start" },
      },
      { type: "text-start", id: "t" },
      { type: "text-delta", id: "t", delta: "Hi" },
      { type: "text-end", id: "t" },
      { type: "message-metadata", messageMetadata: { runId: "r1" } },
      { type: "finish", messageMetadata: { runId: "r1", part: "finish" } },
    ]);
  });

  it("sends a closing finish when resumed after the last chunk", async () => {
    world(4);

    const response = await resumeUIStreamResponse("wrun", {
      startIndex: 5,
      messageMetadata: () => ({ activeStreamId: null }),
    });

    expect(await chunksIn(response)).toEqual([
      { type: "finish", messageMetadata: { activeStreamId: null } },
    ]);
  });

  it("maps a run's error text through onError", async () => {
    world(1, () => readable([{ type: "error", errorText: "secret" }]));

    const response = await resumeUIStreamResponse("wrun", {
      onError: (error) => `failed: ${String(error).length}`,
    });

    expect(await chunksIn(response)).toEqual([
      { type: "error", errorText: "failed: 6" },
    ]);
  });

  it("ends the stream with an error chunk when reading it fails", async () => {
    let reads = 0;

    world(-1, () => {
      reads += 1;

      return reads === 1
        ? readable()
        : new ReadableStream({
            pull() {
              throw new Error("world down");
            },
          });
    });

    const response = await resumeUIStreamResponse("wrun", {
      onError: (error) =>
        error instanceof Error ? error.message : "unknown error",
    });

    expect(await chunksIn(response)).toEqual([
      { type: "error", errorText: "world down" },
    ]);
  });

  it("answers before the run writes its next chunk and keeps it alive", async () => {
    world(-1, () => new ReadableStream());

    const controller = new AbortController();

    const response = await resumeUIStreamResponse("wrun", {
      keepAliveMs: 10,
      signal: controller.signal,
    });

    expect(response.status).toBe(200);

    const reader = response
      .body!.pipeThrough(new TextDecoderStream())
      .getReader();

    expect((await reader.read()).value).toBe(": stream-open\n\n");
    expect((await reader.read()).value).toBe(": keep-alive\n\n");
    await reader.cancel();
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
