import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expect, it, vi } from "vitest";

import {
  postgresStreamStore,
  consumeSseStreamInto,
  resumableStreamContext,
  resumeFromStore,
  teeToStore,
  writeToStore,
} from "../../src/streams/index.ts";
import { redisStreamStore } from "../../src/streams/redis/index.ts";
import { testStreamStore } from "../../src/testing/index.ts";
import { fakeRedis, fakeStreamsTransport } from "./fakes.ts";

const fromChunks = (chunks: readonly string[]): ReadableStream<string> =>
  new ReadableStream<string>({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      controller.close();
    },
  });

async function text(stream: ReadableStream<string>): Promise<string> {
  let out = "";

  for await (const chunk of stream) {
    out += chunk;
  }

  return out;
}

describe("postgresStreamStore", () => {
  it("passes the conformance kit", async () => {
    const { transport } = fakeStreamsTransport();

    const report = await testStreamStore(
      postgresStreamStore({ transport, pollMs: 5 }),
    );

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });

  it("round-trips binary chunks and decodes text reads", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });
    await store.open("bin").orThrow();
    await store
      .append("bin", 0, [new Uint8Array([0, 255, 128]), "h\u00E9"])
      .orThrow();
    await store.close("bin").orThrow();

    const bytes: number[][] = [];

    for await (const chunk of store.readBytes!("bin")) {
      bytes.push([...chunk]);
    }

    expect(bytes).toEqual([
      [0, 255, 128],
      [104, 195, 169],
    ]);
    expect(await text(store.read("bin", 1))).toBe("h\u00E9");
  });

  it("sends the module's arguments", async () => {
    const { transport, calls } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, wake: "poll" });
    await store
      .open("s1", { owner: "u1", tenant: "t1", kind: "chat", ttl: 60 })
      .orThrow();
    await store.purge({ olderThan: "2 hours" }).orThrow();

    expect(calls).toEqual([
      {
        fn: "stream_open",
        args: {
          stream_id: "s1",
          owner: "u1",
          tenant: "t1",
          kind: "chat",
          ttl: "60 seconds",
          wake: false,
        },
      },
      { fn: "purge_streams", args: { older_than: "2 hours" } },
    ]);
  });

  it("wakes readers on the stream's private topic", async () => {
    const { transport } = fakeStreamsTransport();
    let onWake: (() => void) | undefined;

    const channel = {
      on: vi.fn((_type: string, _filter: object, callback: () => void) => {
        onWake = callback;

        return channel;
      }),
      subscribe: vi.fn(() => channel),
    };

    const realtime = {
      channel: vi.fn(() => channel),
      removeChannel: vi.fn(async () => "ok"),
    };

    const store = postgresStreamStore({
      transport,
      // SAFETY: the fake implements the channel calls the store makes.
      realtime: realtime as unknown as Pick<
        SupabaseClient,
        "channel" | "removeChannel"
      >,
      pollMs: 60_000,
    });

    await store.open("s2").orThrow();
    const reading = text(store.read("s2"));
    await vi.waitFor(() => {
      expect(onWake).toBeDefined();
    });
    await store.append("s2", 0, ["hi"]).orThrow();
    await store.close("s2").orThrow();
    onWake?.();

    expect(await reading).toBe("hi");
    expect(realtime.channel).toHaveBeenCalledWith("stream:s2", {
      config: { private: true },
    });
    expect(realtime.removeChannel).toHaveBeenCalledOnce();
  });

  it("errors the read with the DbError", async () => {
    const store = postgresStreamStore({
      transport: {
        call: async () => {
          throw Object.assign(new Error("denied"), { code: "42501" });
        },
      },
    });

    await expect(text(store.read("s"))).rejects.toMatchObject({
      kind: "forbidden",
    });
  });

  it("stops reading on abort", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 60_000 });
    await store.open("s3").orThrow();
    const abort = new AbortController();
    const reading = text(store.read("s3", 0, { signal: abort.signal }));
    abort.abort();

    expect(await reading).toBe("");
  });
});

describe("redisStreamStore", () => {
  it("passes the conformance kit with and without a subscriber", async () => {
    const { client, subscriber } = fakeRedis();

    for (const store of [
      redisStreamStore({ client, pollMs: 5 }),
      redisStreamStore({ client, subscriber, keyPrefix: "app:s" }),
    ]) {
      const report = await testStreamStore(store);

      expect(report.checks.every((check) => check.ok)).toBe(true);
    }
  });

  it("publishes a wake-up per batch and parses intervals", async () => {
    const { client, published } = fakeRedis();
    const store = redisStreamStore({ client });

    expect(await store.open("r", { ttl: "2 hours" }).orThrow()).toBe(true);

    await store.append("r", 0, ["a"]).orThrow();
    await store.append("r", 0, ["a"]).orThrow();

    expect(published).toEqual(["bsb:stream:r append"]);

    const bad = await store.open("x", { ttl: "soon" });

    expect(bad.ok ? undefined : bad.error.kind).toBe("invalid_input");

    const badDefault = redisStreamStore({ client, ttl: 0 });
    const refused = await badDefault.open("y");

    expect(refused.ok ? undefined : refused.error.kind).toBe("invalid_input");
  });

  it("announces a cancel on its own channel", async () => {
    const { client, published } = fakeRedis();
    const store = redisStreamStore({ client, ttl: "5 minutes" });
    await store.open("c").orThrow();

    expect(await store.cancel("c").orThrow()).toBe(true);
    expect(published).toEqual([
      "bsb:stream:c cancel",
      "bsb:stream:c:cancel cancel",
    ]);
  });

  it("connects with redis from a url", async () => {
    const { client, subscriber } = fakeRedis();
    const connected: string[] = [];

    const node = (name: string) => ({
      ...client,
      ...subscriber,
      async connect() {
        connected.push(name);
      },
      duplicate: () => node("subscriber"),
    });

    const urls: string[] = [];

    const store = redisStreamStore(
      { url: "redis://localhost:6379", pollMs: 5 },
      async () => ({
        createClient(options: { url: string }) {
          urls.push(options.url);

          return node("client");
        },
      }),
    );

    const report = await testStreamStore(store);

    expect(report.checks.every((check) => check.ok)).toBe(true);
    expect(urls).toEqual(["redis://localhost:6379"]);
    expect(connected.toSorted()).toEqual(["client", "subscriber"]);

    const missing = redisStreamStore(
      { url: "redis://localhost:6379" },
      async () => undefined,
    );

    const result = await missing.open("m");

    expect(result.ok ? undefined : result.error.message).toMatch(
      /pnpm add redis/,
    );
  });
});

describe("writeToStore", () => {
  it("stores a stream nobody reads live", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });

    expect(
      await writeToStore(store, "w1", fromChunks(["x", "y"]), {
        flushMs: 1,
      }).orThrow(),
    ).toBe(2);
    expect(await text(store.read("w1"))).toBe("xy");
  });
});

describe("teeToStore", () => {
  it("passes the stream through and stores every chunk at its index", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });

    const { stream, persisted } = teeToStore(
      store,
      "t1",
      fromChunks(["a", "b", "c"]),
      { flushMs: 1, kind: "chat" },
    );

    expect(await text(stream)).toBe("abc");
    expect(await persisted.orThrow()).toBe(3);
    expect(await text(store.read("t1", 1))).toBe("bc");
    expect((await store.status("t1").orThrow())?.closed).toBe(true);
  });

  it("flushes on size and calls onCancel once", async () => {
    const { client } = fakeRedis();
    const store = redisStreamStore({ client });
    await store.open("t2").orThrow();
    await store.cancel("t2").orThrow();
    const onCancel = vi.fn();

    const { stream, persisted } = teeToStore(
      store,
      "t2",
      fromChunks(["xx", "yy", "zz"]),
      { flushBytes: 2, onCancel },
    );

    await text(stream);

    expect(await persisted.orThrow()).toBe(3);
    expect(onCancel).toHaveBeenCalledOnce();
  });

  it("keeps storing after the live client disconnects", async () => {
    const { client } = fakeRedis();
    const store = redisStreamStore({ client });

    const { stream, persisted } = teeToStore(
      store,
      "t3",
      fromChunks(["1", "2"]),
    );

    await stream.cancel();

    expect(await persisted.orThrow()).toBe(2);
    expect(await text(store.read("t3"))).toBe("12");
  });

  it("returns the store's error and the source's error", async () => {
    const { client } = fakeRedis();
    const store = redisStreamStore({ client });
    await store.open("t4").orThrow();
    await store.close("t4").orThrow();
    const closed = teeToStore(store, "t4", fromChunks(["a"]));
    await text(closed.stream);
    const result = await closed.persisted;

    expect(result.ok ? undefined : result.error.hint).toBe("STREAM_CLOSED");

    const failing = new ReadableStream<string>({
      start(controller) {
        controller.enqueue("a");
        controller.error(new Error("model failed"));
      },
    });

    const broken = teeToStore(store, "t5", failing);
    await text(broken.stream).catch(() => undefined);
    const outcome = await broken.persisted;

    expect(outcome.ok).toBe(false);
    expect((await store.status("t5").orThrow())?.closed).toBe(true);

    const refused = redisStreamStore({
      client: {
        ...client,
        hSetNX: async () => {
          throw new Error("down");
        },
      },
    });

    const notOpened = teeToStore(refused, "t6", fromChunks(["a"]));

    expect((await notOpened.persisted).ok).toBe(false);
  });
});

describe("resumeFromStore", () => {
  it("resumes from an index and says when there is nothing", async () => {
    const { client } = fakeRedis();
    const store = redisStreamStore({ client });

    expect(await resumeFromStore(store, "none").orThrow()).toBeUndefined();

    await store.open("r1").orThrow();
    await store.append("r1", 0, ["a", "b"]).orThrow();
    await store.close("r1").orThrow();
    const rest = await resumeFromStore(store, "r1", { fromIdx: 1 }).orThrow();

    expect(rest && (await text(rest))).toBe("b");
    expect(
      await resumeFromStore(store, "r1", {
        fromIdx: 2,
        signal: new AbortController().signal,
      }).orThrow(),
    ).toBeUndefined();
  });
});

describe("resumableStreamContext", () => {
  it("tees a new stream and resumes it from a character offset", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });
    const pending: Promise<unknown>[] = [];

    const context = resumableStreamContext(store, {
      flushMs: 1,
      replayFinished: true,
      waitUntil: (promise) => pending.push(promise),
    });

    expect(await context.hasExistingStream("r1")).toBeNull();

    const live = await context.createNewResumableStream("r1", () =>
      fromChunks(["hello ", "world"]),
    );

    expect(await text(live!)).toBe("hello world");

    await Promise.all(pending);

    expect(await context.hasExistingStream("r1")).toBe("DONE");
    expect(await text((await context.resumeExistingStream("r1", 3))!)).toBe(
      "lo world",
    );
    expect(await context.resumeExistingStream("missing")).toBeUndefined();
  });

  it("matches resumable-stream: undefined when missing, null when finished", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });
    const pending: Promise<unknown>[] = [];

    const context = resumableStreamContext(store, {
      flushMs: 1,
      waitUntil: (promise) => pending.push(promise),
    });

    expect(await context.resumeExistingStream("n1")).toBeUndefined();

    const first = await context.resumableStream("n1", () =>
      fromChunks(["ab", "cd"]),
    );

    expect(await text(first!)).toBe("abcd");

    await Promise.all(pending);

    expect(await context.resumeExistingStream("n1")).toBeNull();
    expect(
      await context.resumableStream("n1", () => fromChunks(["never"])),
    ).toBeNull();
  });

  it("joins a running stream with resumableStream instead of restarting it", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });
    let makes = 0;
    const context = resumableStreamContext(store, { flushMs: 1 });

    const make = () => {
      makes += 1;

      return new ReadableStream<string>({
        async start(controller) {
          controller.enqueue("one ");
          await new Promise<void>((resolve) => {
            setTimeout(resolve, 30);
          });
          controller.enqueue("two");
          controller.close();
        },
      });
    };

    const live = await context.resumableStream("j1", make);
    await new Promise<void>((resolve) => {
      setTimeout(resolve, 10);
    });
    const joined = await context.resumableStream("j1", make, 4);

    expect(await text(joined!)).toBe("two");
    expect(await text(live!)).toBe("one two");
    expect(makes).toBe(1);
  });
});

describe("consumeSseStreamInto", () => {
  it("stores the response's SSE text under an id the app can save", async () => {
    const { transport } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });
    const ids: string[] = [];
    const pending: Promise<unknown>[] = [];

    await consumeSseStreamInto(store, {
      streamId: "s-1",
      flushMs: 1,
      onStreamId: (id) => {
        ids.push(id);
      },
      waitUntil: (promise) => pending.push(promise),
    })({ stream: fromChunks(["data: a\n\n", "data: b\n\n"]) });
    await Promise.all(pending);

    expect(ids).toEqual(["s-1"]);
    expect(await text(store.read("s-1", 0))).toBe("data: a\n\ndata: b\n\n");
  });
});

describe("redisStreamStore reader", () => {
  it("hides another owner's stream from a reader and keeps it for the writer", async () => {
    const { client } = fakeRedis();
    const writer = redisStreamStore({ client });
    const mine = redisStreamStore({ client, reader: "u1" });
    const theirs = redisStreamStore({ client, reader: "u2" });

    await writer.open("o1", { owner: "u1" }).orThrow();
    await writer.append("o1", 0, ["hi"]).orThrow();

    expect((await mine.status("o1").orThrow())?.next).toBe(1);
    expect(await theirs.status("o1").orThrow()).toBeUndefined();
    expect(await text(theirs.read("o1", 0))).toBe("");
    expect(await theirs.cancel("o1").orThrow()).toBe(false);
    expect(await mine.cancel("o1").orThrow()).toBe(true);
  });
});

describe("teeToStore flushBytes", () => {
  it("counts UTF-8 bytes, not characters", async () => {
    const { transport, calls } = fakeStreamsTransport();
    const store = postgresStreamStore({ transport, pollMs: 5 });

    // Two characters of three bytes each reach flushBytes 6 at once.
    const teed = teeToStore(store, "bytes", fromChunks(["\u20AC", "\u20AC"]), {
      flushBytes: 6,
      flushMs: 60_000,
    });

    await text(teed.stream);
    await teed.persisted.orThrow();

    const appends = calls.filter((call) => call.fn === "stream_append");

    expect(appends).toHaveLength(1);
  });
});
