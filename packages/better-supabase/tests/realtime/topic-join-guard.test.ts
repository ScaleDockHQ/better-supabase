import { RealtimeClient as SocketClient } from "@supabase/supabase-js";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { RealtimeClient } from "../../src/realtime/index.ts";

import { toBase64Url } from "../../src/core/base64.ts";
import { DbException } from "../../src/core/db-exception.ts";
import { defineTopic } from "../../src/realtime/index.ts";

const frames: string[] = [];

// Stands in for the WebSocket realtime-js opens, answers joins and leaves at
// once and records every frame, so a test counts the joins it sent.
class FakeSocket {
  static readonly CONNECTING = 0;
  static readonly OPEN = 1;
  static readonly CLOSING = 2;
  static readonly CLOSED = 3;
  readyState = 0;
  binaryType = "arraybuffer";
  bufferedAmount = 0;
  onopen: ((event: object) => void) | undefined;
  onmessage: ((event: { data: string }) => void) | undefined;
  onclose: ((event: object) => void) | undefined;

  constructor() {
    setTimeout(() => {
      this.readyState = 1;
      this.onopen?.({});
    }, 0);
  }

  send(data: unknown): void {
    if (typeof data !== "string") {
      return;
    }

    const [joinRef, ref, topic, event] = JSON.parse(data) as unknown[];
    frames.push(String(event));

    if (event === "phx_join" || event === "phx_leave") {
      queueMicrotask(() => {
        this.onmessage?.({
          data: JSON.stringify([
            joinRef,
            ref,
            topic,
            "phx_reply",
            { status: "ok", response: {} },
          ]),
        });
      });
    }
  }

  close(): void {
    this.readyState = 3;
    setTimeout(() => {
      this.onclose?.({ code: 1000, wasClean: true });
    }, 0);
  }

  addEventListener(): void {
    // realtime-js sets the on* handlers.
  }

  removeEventListener(): void {
    // realtime-js sets the on* handlers.
  }
}

const sockets: SocketClient[] = [];

function socketClient(token: string | undefined): RealtimeClient {
  const realtime = new SocketClient("wss://x.supabase.co/realtime/v1", {
    params: { apikey: "k" },
    // SAFETY: FakeSocket implements the WebSocket members realtime-js uses.
    transport: FakeSocket as unknown as typeof WebSocket,
    heartbeatIntervalMs: 3_600_000,
  });

  sockets.push(realtime);

  if (token !== undefined) {
    // A manual token: the join keeps it instead of reading a session.
    void realtime.setAuth(token);
  }

  return {
    channel: (topic, options) => realtime.channel(topic, options),
    getChannels: () => realtime.getChannels(),
    removeChannel: (channel) => realtime.removeChannel(channel),
    realtime,
  };
}

const HOUR_S = 3600;

function token(claims: Record<string, unknown>): string {
  const now = Math.floor(Date.now() / 1000);

  return [
    toBase64Url(JSON.stringify({ alg: "ES256", typ: "JWT" })),
    toBase64Url(
      JSON.stringify({ sub: "u1", exp: now + HOUR_S, iat: now, ...claims }),
    ),
    "sig",
  ].join(".");
}

const joins = () => frames.filter((frame) => frame === "phx_join").length;

const settle = async (ready: Promise<void>) => {
  try {
    await ready;

    return;
  } catch (error) {
    return error;
  }
};

const posts = defineTopic("organization:{organizationId}:posts:{postId}", {
  permission: "posts.read",
});

const VALUES = { organizationId: "o1", postId: "p1" };

afterEach(async () => {
  await Promise.all(sockets.map((each) => each.removeAllChannels()));
  await Promise.all(sockets.map((each) => each.disconnect()));
  sockets.length = 0;
  frames.length = 0;
});

describe("the join guard on a topic with a permission", () => {
  it("skips the join with a forbidden DbException when the claims lack the key", async () => {
    const client = socketClient(
      token({ permissions: { o1: ["posts.write"] } }),
    );

    const onStatus = vi.fn();

    const sub = posts.subscribe(client, VALUES, {}, { onStatus, lingerMs: 0 });
    const error = await settle(sub.ready);

    expect(error).toBeInstanceOf(DbException);
    expect(error).toMatchObject({
      kind: "forbidden",
      hint: "REALTIME_JOIN_FORBIDDEN",
    });
    expect(onStatus).toHaveBeenLastCalledWith("error", error);
    expect(joins()).toBe(0);
    await sub.unsubscribe();
  });

  it("returns the forbidden error from track after a skipped join", async () => {
    const room = defineTopic("organization:{organizationId}:rooms:{roomId}", {
      permission: "rooms.read",
      presence: true,
    });

    const client = socketClient(token({ permissions: { o1: [] } }));

    const sub = room.subscribe(
      client,
      { organizationId: "o1", roomId: "r1" },
      {},
      { lingerMs: 0 },
    );

    const tracked = await sub.track({ name: "Ada" });
    expect(tracked.ok ? null : tracked.error).toMatchObject({
      kind: "forbidden",
      hint: "REALTIME_JOIN_FORBIDDEN",
    });
    expect(joins()).toBe(0);
    await sub.unsubscribe();
  });

  it("joins when the claims hold the key or a wildcard over it", async () => {
    for (const keys of [["posts.read"], ["posts.*"], ["*"]]) {
      const client = socketClient(token({ permissions: { o1: keys } }));
      const sub = posts.subscribe(client, VALUES, {}, { lingerMs: 0 });

      expect(await settle(sub.ready)).toBeUndefined();
      await sub.unsubscribe();
    }

    expect(joins()).toBe(3);
  });

  it("joins as before when the claims can't answer", async () => {
    const unknown = [
      undefined,
      token({}),
      token({ permissions: { o2: ["posts.read"] } }),
      token({ permissions: { o1: [] }, permissions_truncated: true }),
      token({ permissions: { o1: { h: "x", b: "AA" } } }),
    ];

    for (const each of unknown) {
      const client = socketClient(each);
      const sub = posts.subscribe(client, VALUES, {}, { lingerMs: 0 });

      expect(await settle(sub.ready)).toBeUndefined();
      await sub.unsubscribe();
    }

    expect(joins()).toBe(unknown.length);
  });

  it("joins as before when the token has expired", async () => {
    const client = socketClient(
      token({
        permissions: { o1: [] },
        exp: Math.floor(Date.now() / 1000) - 1,
      }),
    );

    const sub = posts.subscribe(client, VALUES, {}, { lingerMs: 0 });

    expect(await settle(sub.ready)).toBeUndefined();
    expect(joins()).toBe(1);
    await sub.unsubscribe();
  });

  it("joins as before on a topic without a permission", async () => {
    const plain = defineTopic("organization:{organizationId}:feed");
    const client = socketClient(token({ permissions: { o1: [] } }));

    const sub = plain.subscribe(
      client,
      { organizationId: "o1" },
      {},
      { lingerMs: 0 },
    );

    expect(await settle(sub.ready)).toBeUndefined();
    expect(joins()).toBe(1);
    await sub.unsubscribe();
  });

  it("joins as before when the permission sets guard: false", async () => {
    const shared = defineTopic("organization:{organizationId}:docs:{docId}", {
      permission: { key: "docs.read", guard: false },
    });

    const client = socketClient(token({ permissions: { o1: [] } }));

    const sub = shared.subscribe(
      client,
      { organizationId: "o1", docId: "d1" },
      {},
      { lingerMs: 0 },
    );

    expect(await settle(sub.ready)).toBeUndefined();
    expect(joins()).toBe(1);
    await sub.unsubscribe();
  });

  it("sends no join for any of many refused subscriptions on one socket", async () => {
    const client = socketClient(
      token({ permissions: { o1: ["posts.write"] } }),
    );

    const subs = Array.from({ length: 20 }, (_, index) =>
      posts.subscribe(
        client,
        { organizationId: "o1", postId: `p${String(index)}` },
        {},
        { lingerMs: 0 },
      ),
    );

    const errors = await Promise.all(subs.map((sub) => settle(sub.ready)));

    expect(errors.every((error) => error instanceof DbException)).toBe(true);
    expect(joins()).toBe(0);

    const allowed = socketClient(
      token({ permissions: { o1: ["posts.read"] } }),
    );

    const sub = posts.subscribe(allowed, VALUES, {}, { lingerMs: 0 });

    await sub.ready;
    expect(joins()).toBe(1);
    await Promise.all([...subs, sub].map((each) => each.unsubscribe()));
  });
});
