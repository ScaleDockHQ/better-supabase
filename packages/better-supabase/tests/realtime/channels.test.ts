import { describe, expect, it, vi } from "vitest";

import type { Subscriber } from "../../src/realtime/channels.ts";
import type { RealtimeClient, TopicMessage } from "../../src/realtime/index.ts";

import { joinTopic } from "../../src/realtime/channels.ts";

function fakeClient() {
  let broadcast: ((raw: Record<string, unknown>) => void) | undefined;
  let report: ((status: string) => void) | undefined;
  let payload: Record<string, unknown> = {};

  const client = {
    channel: vi.fn((_topic: string, options: { config: unknown }) => {
      payload = { config: options.config };

      const channel = {
        joinPush: { payload: () => payload },
        updateJoinPayload: (next: Record<string, unknown>) => {
          payload = { ...payload, ...next };
        },
        on: (
          type: string,
          _filter: unknown,
          listener: (raw: Record<string, unknown>) => void,
        ) => {
          if (type === "broadcast") {
            broadcast = listener;
          }

          return channel;
        },
        subscribe: (callback: (status: string) => void) => {
          report = callback;
          queueMicrotask(() => {
            callback("SUBSCRIBED");
          });

          return channel;
        },
        untrack: vi.fn(async () => "ok"),
      };

      return channel;
    }),
    removeChannel: vi.fn(async () => "ok" as const),
    realtime: {
      setAuth: vi.fn(async () => undefined),
      accessTokenValue: null as string | null,
    },
  };

  return {
    // SAFETY: joinTopic calls only these members.
    client: client as unknown as RealtimeClient,
    raw: client,
    send: (raw: Record<string, unknown>) => broadcast?.(raw),
    status: (value: string) => report?.(value),
    payload: () => payload,
  };
}

function subscriber() {
  const messages: TopicMessage[] = [];
  const resync = vi.fn();

  const value: Subscriber = {
    onStatus: undefined,
    receive: (message) => messages.push(message),
    resync,
  };

  return { value, messages, resync };
}

const tick = () =>
  new Promise((resolve) => {
    setTimeout(resolve, 0);
  });

describe("joinTopic replay", () => {
  it("delivers replayed broadcasts once and resyncs only without replay", async () => {
    const { client, send, status, payload } = fakeClient();
    const { value, messages, resync } = subscriber();

    const { shared, leave } = joinTopic(
      client,
      "room:r1",
      true,
      false,
      false,
      value,
      { replay: { limit: 5 }, lingerMs: 0 },
    );

    await shared.ready;
    send({ event: "said", payload: 1, meta: { id: "a" } });
    status("CHANNEL_ERROR");

    expect(payload()).toMatchObject({
      config: { broadcast: { replay: { limit: 5 } } },
    });

    status("SUBSCRIBED");
    send({ event: "said", payload: 1, meta: { id: "a", replayed: true } });
    send({ event: "said", payload: 2, meta: { id: "b", replayed: true } });

    expect(messages).toEqual([
      { event: "said", payload: 1, topic: "room:r1" },
      { event: "said", payload: 2, topic: "room:r1", replayed: true },
    ]);
    expect(resync).not.toHaveBeenCalled();

    await leave();
  });

  it("resyncs after a rejoin when the topic has no replay", async () => {
    const { client, status } = fakeClient();
    const { value, resync } = subscriber();

    const { shared, leave } = joinTopic(
      client,
      "room:r2",
      true,
      false,
      false,
      value,
      { lingerMs: 0 },
    );

    await shared.ready;
    status("CHANNEL_ERROR");
    status("SUBSCRIBED");

    expect(resync).toHaveBeenCalledOnce();

    await leave();
  });

  it("never replays a public topic", async () => {
    const { client, status, payload } = fakeClient();
    const { value, resync } = subscriber();

    const { shared, leave } = joinTopic(
      client,
      "room:r3",
      false,
      false,
      false,
      value,
      { replay: {}, lingerMs: 0 },
    );

    await shared.ready;
    status("CHANNEL_ERROR");

    expect(payload()).not.toHaveProperty("config.broadcast.replay");

    status("SUBSCRIBED");

    expect(resync).toHaveBeenCalledOnce();

    await leave();
  });
});

describe("joinTopic linger", () => {
  it("keeps the channel and its presence through a quick rejoin", async () => {
    const { client, raw } = fakeClient();
    const first = subscriber();

    const joined = joinTopic(
      client,
      "room:r4",
      true,
      false,
      true,
      first.value,
      { lingerMs: 20 },
    );

    await joined.shared.ready;
    joined.shared.tracker = first.value;
    await joined.leave();

    expect(raw.removeChannel).not.toHaveBeenCalled();

    const again = joinTopic(
      client,
      "room:r4",
      true,
      false,
      true,
      subscriber().value,
      { lingerMs: 0 },
    );

    expect(again.shared).toBe(joined.shared);
    expect(again.shared.tracker).toBe(first.value);

    await new Promise((resolve) => {
      setTimeout(resolve, 30);
    });

    expect(raw.removeChannel).not.toHaveBeenCalled();

    await again.leave();

    expect(raw.removeChannel).toHaveBeenCalledOnce();
  });

  it("joins afresh for another user", async () => {
    const { client, raw } = fakeClient();

    const token = (sub: string) =>
      `x.${Buffer.from(JSON.stringify({ sub })).toString("base64url")}.y`;

    raw.realtime.accessTokenValue = token("u1");

    const joined = joinTopic(
      client,
      "room:r5",
      true,
      false,
      false,
      subscriber().value,
    );

    await joined.shared.ready;
    await joined.leave();
    raw.realtime.accessTokenValue = token("u2");

    const again = joinTopic(
      client,
      "room:r5",
      true,
      false,
      false,
      subscriber().value,
      { lingerMs: 0 },
    );

    expect(again.shared).not.toBe(joined.shared);
    expect(raw.removeChannel).toHaveBeenCalledOnce();

    await tick();
    await again.leave();
  });
});
