import type { RealtimeChannel } from "@supabase/supabase-js";

import { afterEach, describe, expect, it, vi } from "vitest";

import { createReplayCursor, heartbeatOf } from "../../src/realtime/replay.ts";

function fakeChannel() {
  let payload: Record<string, unknown> = {
    access_token: "t",
    config: { private: true, broadcast: { self: false } },
  };

  const channel = {
    joinPush: { payload: () => payload },
    updateJoinPayload: (next: Record<string, unknown>) => {
      payload = { ...payload, ...next };
    },
  };

  return {
    // SAFETY: the cursor reads only joinPush.payload and updateJoinPayload.
    channel: channel as unknown as RealtimeChannel,
    payload: () => payload,
  };
}

afterEach(() => {
  vi.useRealTimers();
});

describe("createReplayCursor", () => {
  it("asks for a replay from before the disconnect and clears it after the rejoin", () => {
    vi.useFakeTimers({ now: 100_000 });
    const { channel, payload } = fakeChannel();

    const cursor = createReplayCursor(channel, {
      enabled: true,
      heartbeatMs: 1000,
      overflow: vi.fn(),
    });

    expect(cursor.enabled).toBe(true);

    cursor.lost();
    vi.advanceTimersByTime(500);
    cursor.lost();

    expect(payload()).toEqual({
      access_token: "t",
      config: {
        private: true,
        broadcast: { self: false, replay: { since: 88_000, limit: 25 } },
      },
    });
    expect(cursor.rejoined()).toBe(true);
    expect(payload()["config"]).toEqual({
      private: true,
      broadcast: { self: false },
    });
  });

  it("drops replayed copies by id and reports a full replay once", () => {
    const { channel } = fakeChannel();
    const overflow = vi.fn();

    const cursor = createReplayCursor(channel, {
      enabled: true,
      limit: 2,
      overflow,
    });

    expect(cursor.accept({ id: "a" })).toBe(true);
    expect(cursor.accept(undefined)).toBe(true);

    cursor.lost();

    expect(cursor.rejoined()).toBe(true);
    expect(cursor.accept({ id: "a", replayed: true })).toBe(false);
    expect(overflow).not.toHaveBeenCalled();
    expect(cursor.accept({ id: "b", replayed: true })).toBe(true);
    expect(cursor.accept({ id: "c", replayed: true })).toBe(true);
    expect(overflow).toHaveBeenCalledOnce();
  });

  it("forgets the oldest ids past its window", () => {
    const { channel } = fakeChannel();

    const cursor = createReplayCursor(channel, {
      enabled: true,
      overflow: vi.fn(),
    });

    for (let index = 0; index <= 512; index += 1) {
      cursor.accept({ id: String(index) });
    }

    expect(cursor.accept({ id: "0" })).toBe(true);
    expect(cursor.accept({ id: "512" })).toBe(false);
  });

  it("resyncs without replay, and after a gap longer than an hour", () => {
    vi.useFakeTimers({ now: 0 });
    const { channel } = fakeChannel();
    const overflow = vi.fn();

    const off = createReplayCursor(channel, { enabled: false, overflow });

    expect(off.rejoined()).toBe(false);

    off.lost();

    expect(off.rejoined()).toBe(false);

    const on = createReplayCursor(channel, {
      enabled: true,
      limit: 1,
      overflow,
    });

    on.lost();
    vi.advanceTimersByTime(60 * 60 * 1000 + 1);

    expect(on.rejoined()).toBe(false);

    on.accept({ id: "x", replayed: true });

    expect(overflow).not.toHaveBeenCalled();
  });

  it("is off for a channel without updateJoinPayload", () => {
    // SAFETY: a channel from an older realtime-js has no join payload API.
    const bare = {} as RealtimeChannel;

    const cursor = createReplayCursor(bare, {
      enabled: true,
      overflow: vi.fn(),
    });

    expect(cursor.enabled).toBe(false);

    cursor.lost();

    expect(cursor.rejoined()).toBe(false);
  });

  it("allows up to 100 replayed messages on private channels while keeping 25 as the default", () => {
    vi.useFakeTimers({ now: 100_000 });
    const { channel, payload } = fakeChannel();
    const overflow = vi.fn();

    const custom = createReplayCursor(channel, {
      enabled: true,
      limit: 100,
      heartbeatMs: 1000,
      overflow,
    });

    custom.lost();

    expect(
      (
        payload()["config"] as {
          broadcast: { replay: { since: number; limit: number } };
        }
      ).broadcast.replay.limit,
    ).toBe(100);
    expect(custom.rejoined()).toBe(true);

    // Clamps values above the 100-message private channel cap.
    const capped = createReplayCursor(channel, {
      enabled: true,
      limit: 250,
      heartbeatMs: 1000,
      overflow,
    });

    capped.lost();

    expect(
      (
        payload()["config"] as {
          broadcast: { replay: { since: number; limit: number } };
        }
      ).broadcast.replay.limit,
    ).toBe(100);
  });
});

describe("heartbeatOf", () => {
  it("reads a positive heartbeat interval", () => {
    expect(heartbeatOf({ heartbeatIntervalMs: 30_000 })).toBe(30_000);
    expect(heartbeatOf({ heartbeatIntervalMs: 0 })).toBeUndefined();
    expect(heartbeatOf({})).toBeUndefined();
  });
});
