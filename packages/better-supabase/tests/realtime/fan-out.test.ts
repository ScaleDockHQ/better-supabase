import type { StandardSchemaV1 } from "@standard-schema/spec";

import { afterEach, describe, expect, it, vi } from "vitest";

import type { BlockTransport } from "../../src/core/block-transport.ts";
import type { RealtimeClient } from "../../src/realtime/index.ts";

import { defineTopic } from "../../src/realtime/index.ts";

const title: StandardSchemaV1<unknown, { title: string }> = {
  "~standard": {
    version: 1,
    vendor: "test",
    validate: (value) =>
      typeof (value as { title?: unknown } | null)?.title === "string"
        ? { value: { title: (value as { title: string }).title } }
        : { issues: [{ message: "title is required" }] },
  },
};

const inbox = defineTopic("inbox:{userId}", { events: { created: title } });

const source = {
  type: "post.created",
  tenant: "o1",
  actorId: "u0",
  payload: { postId: "p1" },
  subject: null,
};

const people = (count: number) =>
  Array.from({ length: count }, (_, index) => ({
    principal: `u${String(index + 1)}`,
  }));

function httpClient() {
  const httpSend = vi.fn(async () => ({ success: true }));

  const client = {
    getChannels: () => [],
    channel: (topic: string) => ({ topic: `realtime:${topic}`, httpSend }),
    removeChannel: async () => "ok" as const,
    realtime: { setAuth: async () => undefined },
  };

  // SAFETY: fanOut calls only these members.
  return { client: client as unknown as RealtimeClient, httpSend };
}

interface Call {
  readonly schema: string;
  readonly fn: string;
  readonly args: Readonly<Record<string, unknown>>;
}

function recorder(fail?: (call: Call, index: number) => Error | undefined) {
  const calls: Call[] = [];

  const transport: BlockTransport = {
    async call(schema, fn, args) {
      const call = { schema, fn, args };
      calls.push(call);
      const failure = fail?.(call, calls.length - 1);

      if (failure !== undefined) {
        throw failure;
      }

      // SAFETY: the test passes an array of messages.
      return (args["messages"] as readonly unknown[]).length;
    },
  };

  return { transport, calls };
}

afterEach(() => {
  vi.useRealTimers();
});

describe("topic.fanOut with a transport", () => {
  it("sends every kept subscriber through broadcast_many in batches", async () => {
    const { client, httpSend } = httpClient();
    const { transport, calls } = recorder();
    const subscribers = people(5);

    const result = await inbox
      .fanOut(client, {
        subscribers,
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
        batch: { size: 2, pauseMs: 0 },
      })
      .orThrow();

    expect(result).toEqual({ sent: subscribers, skipped: [], failed: [] });
    expect(httpSend).not.toHaveBeenCalled();
    expect(calls.map((call) => [call.schema, call.fn])).toEqual([
      ["better_supabase", "broadcast_many"],
      ["better_supabase", "broadcast_many"],
      ["better_supabase", "broadcast_many"],
    ]);
    expect(calls[0]?.args).toEqual({
      messages: [
        {
          topic: "inbox:u1",
          event: "created",
          payload: { title: "Hi" },
          private: true,
        },
        {
          topic: "inbox:u2",
          event: "created",
          payload: { title: "Hi" },
          private: true,
        },
      ],
    });
    expect(calls[2]?.args["messages"]).toHaveLength(1);
  });

  it("calls the function in the schema it is given", async () => {
    const { client } = httpClient();
    const { transport, calls } = recorder();

    await inbox
      .fanOut(client, {
        subscribers: people(1),
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
        schema: "api",
      })
      .orThrow();

    expect(calls[0]?.schema).toBe("api");
  });

  it("waits pauseMs between batches and not after the last", async () => {
    vi.useFakeTimers();
    const { client } = httpClient();
    const { transport, calls } = recorder();

    const pending = inbox
      .fanOut(client, {
        subscribers: people(3),
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
        batch: { size: 1, pauseMs: 100 },
      })
      .orThrow();

    await vi.advanceTimersByTimeAsync(0);
    expect(calls).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(99);
    expect(calls).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(calls).toHaveLength(2);
    await vi.advanceTimersByTimeAsync(100);
    expect(calls).toHaveLength(3);
    expect((await pending).sent).toHaveLength(3);
  });

  it("puts a failed batch's subscribers in failed and sends the rest", async () => {
    const { client } = httpClient();

    const { transport } = recorder((_call, index) =>
      index === 0
        ? Object.assign(new Error("permission denied"), { code: "42501" })
        : undefined,
    );

    const subscribers = people(3);

    const result = await inbox
      .fanOut(client, {
        subscribers,
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
        batch: { size: 2, pauseMs: 0 },
      })
      .orThrow();

    expect(result.sent).toEqual([subscribers[2]]);
    expect(result.failed.map((each) => each.subscriber)).toEqual(
      subscribers.slice(0, 2),
    );
    expect(result.failed[0]?.error.kind).toBe("forbidden");
  });

  it("validates the payload once and sends nothing when it fails", async () => {
    const { client } = httpClient();
    const { transport, calls } = recorder();

    const result = await inbox
      .fanOut(client, {
        subscribers: people(2),
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: 1 },
        source,
        transport,
      })
      .orThrow();

    expect(calls).toEqual([]);
    expect(result.sent).toEqual([]);
    expect(result.failed.map((each) => each.error.kind)).toEqual([
      "validation",
      "validation",
    ]);
  });

  it("fails a subscriber whose topic value is not allowed, and sends the rest", async () => {
    const { client } = httpClient();
    const { transport, calls } = recorder();
    const subscribers = [{ principal: "u1" }, { principal: "bad value" }];

    const result = await inbox
      .fanOut(client, {
        subscribers,
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
      })
      .orThrow();

    expect(result.sent).toEqual([subscribers[0]]);
    expect(result.failed[0]?.subscriber).toBe(subscribers[1]);
    expect(result.failed[0]?.error.kind).toBe("invalid_request");
    expect(calls[0]?.args["messages"]).toHaveLength(1);
  });

  it("sends 40 messages per statement, one statement a second, by default", async () => {
    vi.useFakeTimers();
    const { client } = httpClient();
    const { transport, calls } = recorder();

    const sizes = () =>
      calls.map((call) => (call.args["messages"] as unknown[]).length);

    const pending = inbox
      .fanOut(client, {
        subscribers: people(100),
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
      })
      .orThrow();

    await vi.advanceTimersByTimeAsync(999);
    expect(sizes()).toEqual([40]);
    await vi.advanceTimersByTimeAsync(1001);
    expect(sizes()).toEqual([40, 40, 20]);
    expect((await pending).sent).toHaveLength(100);
  });

  it("refuses a batch size or pause that is out of range", async () => {
    const { client } = httpClient();
    const { transport } = recorder();

    for (const batch of [{ size: 0 }, { size: 1.5 }, { pauseMs: -1 }]) {
      const result = await inbox.fanOut(client, {
        subscribers: people(1),
        values: (subscriber) => ({ userId: subscriber.principal }),
        event: "created",
        payload: { title: "Hi" },
        source,
        transport,
        batch,
      });

      expect(result.ok ? null : result.error.kind).toBe("invalid_request");
    }
  });
});
