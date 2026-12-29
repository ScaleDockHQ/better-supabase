import type { Lock } from "chat";

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ThreadLeaseState } from "../../src/chat-sdk/lease.ts";

import {
  acquireThreadLease,
  ThreadLeaseBusyError,
  ThreadLeaseLostError,
  withThreadLease,
} from "../../src/chat-sdk/lease.ts";

/** Locks with a time to live, as the `chat-sdk-state` module keeps them. */
function lockState(): ThreadLeaseState & { readonly held: Map<string, Lock> } {
  const held = new Map<string, Lock>();
  let minted = 0;

  const live = (threadId: string): Lock | undefined => {
    const lock = held.get(threadId);

    return lock !== undefined && lock.expiresAt > Date.now() ? lock : undefined;
  };

  return {
    held,
    acquireLock: async (threadId, ttlMs) => {
      if (live(threadId) !== undefined) {
        return null;
      }

      minted += 1;

      const lock = {
        threadId,
        token: `token-${minted}`,
        expiresAt: Date.now() + ttlMs,
      };

      held.set(threadId, lock);

      return lock;
    },
    extendLock: async (lock, ttlMs) => {
      const current = live(lock.threadId);

      if (current?.token !== lock.token) {
        return false;
      }

      held.set(lock.threadId, { ...current, expiresAt: Date.now() + ttlMs });

      return true;
    },
    releaseLock: async (lock) => {
      if (held.get(lock.threadId)?.token === lock.token) {
        held.delete(lock.threadId);
      }
    },
  };
}

describe("acquireThreadLease", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-28T10:00:00Z"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("locks the thread under a key of its own, not Chat SDK's thread lock", async () => {
    const state = lockState();

    const lease = await acquireThreadLease("whatsapp:1:2", { state });

    expect([...state.held.keys()]).toEqual(["lease:whatsapp:1:2"]);
    expect(lease.threadId).toBe("whatsapp:1:2");
    expect(lease.expiresAt.epochMilliseconds).toBe(Date.now() + 60_000);

    const scoped = await acquireThreadLease("whatsapp:1:2", {
      state,
      scope: "draft",
    });

    expect([...state.held.keys()]).toEqual([
      "lease:whatsapp:1:2",
      "draft:whatsapp:1:2",
    ]);

    await scoped.release();
    await lease.release();

    expect(state.held.size).toBe(0);
  });

  it("fails at once with a typed error when the thread is held and no wait is set", async () => {
    const state = lockState();

    await acquireThreadLease("t1", { state });

    const failure = await acquireThreadLease("t1", { state }).catch(
      (error: unknown) => error,
    );

    expect(failure).toBeInstanceOf(ThreadLeaseBusyError);
    expect(failure).toMatchObject({
      code: "CHAT_THREAD_LEASE_BUSY",
      threadId: "t1",
      waitedMs: 0,
    });
  });

  it("gives two callers that race one lease", async () => {
    const state = lockState();

    const settled = await Promise.allSettled([
      acquireThreadLease("t1", { state }),
      acquireThreadLease("t1", { state }),
    ]);

    expect(settled.map((each) => each.status).toSorted()).toEqual([
      "fulfilled",
      "rejected",
    ]);
  });

  it("waits for the holder to release, up to the deadline", async () => {
    const state = lockState();
    const holder = await acquireThreadLease("t1", { state });

    const waiting = acquireThreadLease("t1", {
      state,
      waitMs: 5000,
      pollMs: 100,
    });

    await vi.advanceTimersByTimeAsync(1000);
    await holder.release();
    await vi.advanceTimersByTimeAsync(100);

    const lease = await waiting;

    expect(state.held.get("lease:t1")?.token).toBe("token-2");

    await lease.release();
  });

  it("gives up with the time it waited once the deadline passed", async () => {
    const state = lockState();

    await acquireThreadLease("t1", { state, ttlMs: 600_000 });

    const failure = acquireThreadLease("t1", {
      state,
      waitMs: 1000,
      pollMs: 300,
    }).catch((error: unknown) => error);

    await vi.advanceTimersByTimeAsync(1000);

    expect(await failure).toBeInstanceOf(ThreadLeaseBusyError);
    expect(await failure).toMatchObject({ waitedMs: 1000 });
  });

  it("takes a lease whose holder let it run out", async () => {
    const state = lockState();

    await acquireThreadLease("t1", { state, ttlMs: 1000 });

    const waiting = acquireThreadLease("t1", {
      state,
      waitMs: 5000,
      pollMs: 250,
    });

    await vi.advanceTimersByTimeAsync(1000);

    await expect(waiting).resolves.toMatchObject({ threadId: "t1" });
  });

  it("stops waiting when the signal aborts", async () => {
    const state = lockState();
    const controller = new AbortController();

    await acquireThreadLease("t1", { state });

    const failure = acquireThreadLease("t1", {
      state,
      waitMs: 60_000,
      signal: controller.signal,
    }).catch((error: unknown) => error);

    await vi.advanceTimersByTimeAsync(500);
    controller.abort(new Error("the request ended"));
    await vi.advanceTimersByTimeAsync(0);

    expect(await failure).toMatchObject({ message: "the request ended" });
  });

  it("renews a lease it still holds and moves its expiry", async () => {
    const state = lockState();
    const lease = await acquireThreadLease("t1", { state, ttlMs: 1000 });

    await vi.advanceTimersByTimeAsync(800);
    await lease.renew();

    expect(lease.expiresAt.epochMilliseconds).toBe(Date.now() + 1000);

    await lease.renew(5000);

    expect(lease.expiresAt.epochMilliseconds).toBe(Date.now() + 5000);
  });

  it("throws a typed error when it renews a lease another caller took", async () => {
    const state = lockState();
    const lease = await acquireThreadLease("t1", { state, ttlMs: 1000 });

    await vi.advanceTimersByTimeAsync(1500);
    await acquireThreadLease("t1", { state });

    const failure = await lease.renew().catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(ThreadLeaseLostError);
    expect(failure).toMatchObject({
      code: "CHAT_THREAD_LEASE_LOST",
      threadId: "t1",
    });
  });

  it("leaves the next holder's lease alone when a lost lease is released", async () => {
    const state = lockState();
    const lease = await acquireThreadLease("t1", { state, ttlMs: 1000 });

    await vi.advanceTimersByTimeAsync(1500);
    await acquireThreadLease("t1", { state });
    await lease.release();

    expect(state.held.get("lease:t1")?.token).toBe("token-2");
  });

  it("refuses a time to live or a wait that is not a positive number", async () => {
    const state = lockState();

    await expect(
      acquireThreadLease("t1", { state, ttlMs: 0 }),
    ).rejects.toBeInstanceOf(RangeError);

    await expect(
      acquireThreadLease("t1", { state, waitMs: -1 }),
    ).rejects.toBeInstanceOf(RangeError);

    await expect(acquireThreadLease("", { state })).rejects.toBeInstanceOf(
      TypeError,
    );
  });
});

describe("withThreadLease", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-28T10:00:00Z"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("runs the work under the lease and releases it after", async () => {
    const state = lockState();

    const result = await withThreadLease("t1", { state }, async (lease) => {
      expect(state.held.has("lease:t1")).toBe(true);
      expect(lease.signal.aborted).toBe(false);

      return "done";
    });

    expect(result).toBe("done");
    expect(state.held.size).toBe(0);
  });

  it("releases the lease when the work throws", async () => {
    const state = lockState();

    await expect(
      withThreadLease("t1", { state }, async () => {
        throw new Error("the model failed");
      }),
    ).rejects.toThrow("the model failed");

    expect(state.held.size).toBe(0);
  });

  it("runs two callers on one thread one after the other", async () => {
    const state = lockState();
    const order: string[] = [];

    const work = (name: string) => async (): Promise<void> => {
      order.push(`${name} start`);
      await new Promise((resolve) => {
        setTimeout(resolve, 1000);
      });
      order.push(`${name} end`);
    };

    const options = { state, waitMs: 10_000, pollMs: 100 };

    const both = Promise.all([
      withThreadLease("t1", options, work("first")),
      withThreadLease("t1", options, work("second")),
    ]);

    await vi.advanceTimersByTimeAsync(3000);
    await both;

    expect(order).toEqual([
      "first start",
      "first end",
      "second start",
      "second end",
    ]);
  });

  it("renews the lease while the work runs longer than its time to live", async () => {
    const state = lockState();

    const running = withThreadLease("t1", { state, ttlMs: 900 }, async () => {
      await new Promise((resolve) => {
        setTimeout(resolve, 5000);
      });

      return state.held.get("lease:t1")?.token;
    });

    const second = acquireThreadLease("t1", { state }).catch(
      (error: unknown) => error,
    );

    await vi.advanceTimersByTimeAsync(5000);

    await expect(running).resolves.toBe("token-1");
    expect(await second).toBeInstanceOf(ThreadLeaseBusyError);
  });

  it("aborts the work's signal with a typed error once the lease is lost", async () => {
    const state = lockState();
    let reason: unknown;

    const running = withThreadLease(
      "t1",
      { state, ttlMs: 900 },
      async (lease) => {
        // Another process clears the lock, as `forceReleaseLock` does.
        state.held.delete("lease:t1");

        await new Promise((resolve) => {
          lease.signal.addEventListener("abort", resolve);
        });

        ({ reason } = lease.signal);
      },
    );

    await vi.advanceTimersByTimeAsync(300);
    await running;

    expect(reason).toBeInstanceOf(ThreadLeaseLostError);
  });

  it("keeps the work's result when the release fails", async () => {
    const state = lockState();

    const failing: ThreadLeaseState = {
      ...state,
      releaseLock: async () => {
        throw new Error("the database is away");
      },
    };

    await expect(
      withThreadLease("t1", { state: failing }, async () => "sent"),
    ).resolves.toBe("sent");
  });
});
