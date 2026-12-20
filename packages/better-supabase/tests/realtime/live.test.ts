import { describe, expect, it, vi } from "vitest";

import type { RealtimeClient } from "../../src/realtime/index.ts";
import type { SchemaMeta } from "../../src/schema/types.ts";

import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";
import {
  liveCount,
  liveQuery,
  liveTopic,
  realtimeChanges,
} from "../../src/realtime/live.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { schema } from "../fixtures/generated-camel.ts";

const meta: SchemaMeta = {
  ...schema.meta,
  realtime: { customers: { tenant: "organizationId" }, notes: {} },
};

const betterSupabase = createSupabase(defineSchema(meta));
const typed = createSupabase(schema);

function fakeClient(
  first: (topic: string) => readonly [string, unknown?] = () => ["SUBSCRIBED"],
) {
  const channels = new Map<string, Set<(message: unknown) => void>>();

  const statusCallbacks = new Map<
    string,
    (status: string, error?: unknown) => void
  >();

  const client = {
    channel: vi.fn((topic: string, _options: unknown) => {
      const listeners = new Set<(message: unknown) => void>();
      channels.set(topic, listeners);

      const channel = {
        topic,
        on: (
          type: string,
          _filter: unknown,
          listener: (message: unknown) => void,
        ) => {
          if (type === "broadcast") {
            listeners.add(listener);
          }

          return channel;
        },
        subscribe: (callback: (status: string, error?: unknown) => void) => {
          statusCallbacks.set(topic, callback);
          const [status, error] = first(topic);
          queueMicrotask(() => {
            callback(status, error);
          });

          return channel;
        },
      };

      return channel;
    }),
    removeChannel: vi.fn(async (channel: { topic: string }) => {
      channels.delete(channel.topic);
      statusCallbacks.get(channel.topic)?.("CLOSED");

      return "ok" as const;
    }),
    realtime: { setAuth: vi.fn(async () => undefined) },
  };

  const emit = (topic: string) => {
    for (const listener of channels.get(topic) ?? []) {
      listener({ type: "broadcast", event: "change", payload: {} });
    }
  };

  const status = (topic: string, value: string) =>
    statusCallbacks.get(topic)?.(value);

  return {
    client: client as unknown as RealtimeClient,
    raw: client,
    emit,
    status,
  };
}

/**
 * Unsubscribes under fake timers: leaving waits a tick before removing the
 * channel.
 */
async function leaveFaked(live: { unsubscribe(): Promise<void> }) {
  const left = live.unsubscribe();
  await vi.advanceTimersByTimeAsync(1);
  await left;
}

const wait = (ms: number) =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

describe("liveTopic", () => {
  it("scopes tenant tables and requires the tenant", () => {
    expect(liveTopic(betterSupabase.meta, "notes")).toBe("bsb:t:public.notes");
    expect(liveTopic(betterSupabase.meta, "customers", "o1")).toBe(
      "bsb:t:public.customers:o1",
    );
    expect(() => liveTopic(betterSupabase.meta, "customers")).toThrow(
      /pass `tenant`/,
    );
  });

  it("scopes realtime.users tables per user and requires the user", () => {
    const meta = {
      ...betterSupabase.meta,
      realtime: {
        ...betterSupabase.meta.realtime,
        notes: { user: "authorId" },
      },
    };

    expect(liveTopic(meta, "notes", "o1", "u1")).toBe(
      "bsb:t:public.notes:u:u1",
    );
    expect(() => liveTopic(meta, "notes", "o1")).toThrow(/pass `user`/);
  });

  it("rejects an unknown table", () => {
    expect(() => liveTopic(betterSupabase.meta, "nope")).toThrow(
      /unknown table "nope"/,
    );
  });
});

describe("liveQuery join states", () => {
  it("resolves ready on CLOSED and reports subscribed", async () => {
    const { client } = fakeClient(() => ["CLOSED"]);
    const statuses: string[] = [];

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      onStatus: (status) => statuses.push(status),
    });

    await live.ready;

    expect(statuses).toEqual(["joining", "subscribed"]);

    await live.unsubscribe();
  });

  it("rejects ready with the channel error, or a named one", async () => {
    const cause = new Error("denied");

    const { client } = fakeClient((topic) =>
      topic.endsWith("notes") ? ["CHANNEL_ERROR", cause] : ["TIMED_OUT"],
    );

    const errors: (Error | undefined)[] = [];

    const notes = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      onStatus: (status, error) => {
        if (status === "error") {
          errors.push(error);
        }
      },
    });

    await expect(notes.ready).rejects.toBe(cause);

    const customers = liveQuery(betterSupabase, client, ["customers"], {
      tenant: "o1",
      onChange: vi.fn(),
    });

    await expect(customers.ready).rejects.toThrow(
      "Realtime timed_out on bsb:t:public.customers:o1",
    );
    expect(errors).toEqual([cause]);

    await notes.unsubscribe();
    await customers.unsubscribe();
  });

  it("reports an error after the join and the rejoin that follows", async () => {
    const { client, status } = fakeClient();
    const statuses: string[] = [];
    const onChange = vi.fn();

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      debounceMs: 0,
      onStatus: (next) => statuses.push(next),
    });

    await live.ready;
    status("bsb:t:public.notes", "CHANNEL_ERROR");
    status("bsb:t:public.notes", "SUBSCRIBED");
    await wait(5);

    expect(statuses).toEqual(["joining", "subscribed", "error", "subscribed"]);
    expect(onChange).toHaveBeenCalledWith(["notes"]);

    await live.unsubscribe();
  });

  it("retries a failed first join with backoff and refetches once joined", async () => {
    vi.useFakeTimers();

    try {
      let attempt = 0;

      const { client, raw } = fakeClient(() =>
        (attempt += 1) <= 2 ? ["TIMED_OUT"] : ["SUBSCRIBED"],
      );

      const statuses: string[] = [];
      const onChange = vi.fn();

      const live = liveQuery(betterSupabase, client, ["notes"], {
        onChange,
        onStatus: (next) => statuses.push(next),
      });

      await expect(live.ready).rejects.toThrow(/timed_out/);

      await vi.advanceTimersByTimeAsync(1000);

      expect(raw.channel).toHaveBeenCalledTimes(2);

      await vi.advanceTimersByTimeAsync(1999);

      expect(raw.channel).toHaveBeenCalledTimes(2);

      await vi.advanceTimersByTimeAsync(1);

      expect(raw.channel).toHaveBeenCalledTimes(3);
      expect(statuses).toEqual([
        "joining",
        "error",
        "joining",
        "error",
        "joining",
        "subscribed",
      ]);
      expect(onChange).toHaveBeenCalledWith(["notes"]);

      await leaveFaked(live);
    } finally {
      vi.useRealTimers();
    }
  });

  it("stays in error with retry: false and stops retrying on unsubscribe", async () => {
    vi.useFakeTimers();

    try {
      const { client, raw } = fakeClient(() => ["TIMED_OUT"]);

      const once = liveQuery(betterSupabase, client, ["notes"], {
        onChange: vi.fn(),
        retry: false,
      });

      await expect(once.ready).rejects.toThrow(/timed_out/);

      await vi.advanceTimersByTimeAsync(5000);

      expect(raw.channel).toHaveBeenCalledOnce();

      await leaveFaked(once);

      const left = liveQuery(betterSupabase, client, ["notes"], {
        onChange: vi.fn(),
      });

      await expect(left.ready).rejects.toThrow(/timed_out/);

      await leaveFaked(left);
      await vi.advanceTimersByTimeAsync(5000);

      expect(raw.channel).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
    }
  });

  it("drops a channel that never joined so the next live query starts over", async () => {
    let attempt = 0;

    const { client, raw } = fakeClient(() =>
      (attempt += 1) === 1 ? ["TIMED_OUT"] : ["SUBSCRIBED"],
    );

    const failed = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
    });

    await expect(failed.ready).rejects.toThrow(
      "Realtime timed_out on bsb:t:public.notes",
    );
    expect(raw.removeChannel).toHaveBeenCalledOnce();

    const retried = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
    });

    await retried.ready;

    expect(raw.channel).toHaveBeenCalledTimes(2);

    await failed.unsubscribe();
    await retried.unsubscribe();

    expect(raw.removeChannel).toHaveBeenCalledTimes(2);
  });

  it("rejects an unknown status and wraps non-Error causes", async () => {
    const { client } = fakeClient(() => ["WEIRD"]);
    const errors: (Error | undefined)[] = [];

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      onStatus: (status, error) => {
        if (status === "error") {
          errors.push(error);
        }
      },
    });

    await expect(live.ready).rejects.toThrow("Unknown realtime status WEIRD");
    expect(errors[0]?.message).toBe("Unknown realtime status WEIRD");

    const { client: failing } = fakeClient(() => ["CHANNEL_ERROR", "nope"]);

    const wrapped = liveQuery(betterSupabase, failing, ["notes"], {
      onChange: vi.fn(),
    });

    await expect(wrapped.ready).rejects.toThrow("nope");

    await live.unsubscribe();
    await wrapped.unsubscribe();
  });

  it("wraps a rejected setAuth that is not an Error", async () => {
    const { client, raw } = fakeClient();
    raw.realtime.setAuth.mockRejectedValueOnce("no token");
    const errors: (Error | undefined)[] = [];

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      onStatus: (status, error) => {
        if (status === "error") {
          errors.push(error);
        }
      },
    });

    await expect(live.ready).rejects.toThrow("no token");
    expect(errors[0]).toBeInstanceOf(Error);
    expect(errors[0]?.message).toBe("no token");

    await live.unsubscribe();
  });

  it("reports closed with no broadcasting tables and never subscribes", async () => {
    const { client, raw } = fakeClient();
    const statuses: string[] = [];

    const live = liveQuery(betterSupabase, client, ["organizations"], {
      onChange: vi.fn(),
      onStatus: (status) => statuses.push(status),
    });

    await live.ready;

    expect(live.tables).toEqual([]);
    expect(live.unwatched).toEqual(["organizations"]);
    expect(raw.channel).not.toHaveBeenCalled();
    expect(statuses).toEqual(["closed"]);
  });

  it("drops a pending change on unsubscribe and unsubscribes once", async () => {
    const { client, raw, emit } = fakeClient();
    const onChange = vi.fn();
    const statuses: string[] = [];

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      lingerMs: 0,
      debounceMs: 5,
      onStatus: (status) => statuses.push(status),
    });

    await live.ready;
    emit("bsb:t:public.notes");
    await live.unsubscribe();
    await live.unsubscribe();
    await wait(15);

    expect(onChange).not.toHaveBeenCalled();
    expect(raw.removeChannel).toHaveBeenCalledOnce();
    expect(statuses.filter((status) => status === "closed")).toHaveLength(1);
  });

  it("disposes with using", async () => {
    const { client, raw } = fakeClient();
    {
      using live = liveQuery(betterSupabase, client, ["notes"], {
        onChange: vi.fn(),
        lingerMs: 0,
      });

      await live.ready;
    }

    await wait(1);

    expect(raw.removeChannel).toHaveBeenCalledOnce();
  });
});

describe("liveQuery", () => {
  it("watches the broadcasting tables a spec reads and debounces changes", async () => {
    const { client, emit } = fakeClient();
    const onChange = vi.fn();
    const statuses: string[] = [];

    const live = liveQuery(
      betterSupabase,
      client,
      typed.spec.customers.list({
        include: { notes: true, organization: true },
      }),
      {
        tenant: "o1",
        debounceMs: 5,
        onChange,
        onStatus: (status) => statuses.push(status),
      },
    );

    expect(live.tables).toEqual(["customers", "notes"]);
    expect(live.unwatched).toEqual(["organizations"]);

    await live.ready;

    emit("bsb:t:public.customers:o1");
    emit("bsb:t:public.notes");
    emit("bsb:t:public.notes");
    await wait(20);

    expect(onChange).toHaveBeenCalledExactlyOnceWith(["customers", "notes"]);

    await live.unsubscribe();
    emit("bsb:t:public.notes");
    await wait(20);

    expect(onChange).toHaveBeenCalledOnce();
    expect(statuses).toEqual(["joining", "subscribed", "closed"]);
  });

  it("shares one channel per topic and removes it after the last subscriber", async () => {
    const { client, raw, emit } = fakeClient();
    const first = vi.fn();
    const second = vi.fn();

    const a = liveQuery(betterSupabase, client, ["notes"], {
      onChange: first,
      lingerMs: 0,
      debounceMs: 1,
    });

    const b = liveQuery(betterSupabase, client, ["notes"], {
      onChange: second,
      lingerMs: 0,
      debounceMs: 1,
    });

    expect(raw.channel).toHaveBeenCalledOnce();

    await Promise.all([a.ready, b.ready]);

    emit("bsb:t:public.notes");
    await wait(10);

    expect(first).toHaveBeenCalledOnce();
    expect(second).toHaveBeenCalledOnce();

    await a.unsubscribe();

    expect(raw.removeChannel).not.toHaveBeenCalled();

    await b.unsubscribe();

    expect(raw.removeChannel).toHaveBeenCalledOnce();
  });

  it("keeps the channel when a subscriber re-joins in the same tick", async () => {
    const { client, raw, emit } = fakeClient();

    const first = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
    });

    await first.ready;
    const leaving = first.unsubscribe();
    const onChange = vi.fn();

    const second = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      lingerMs: 0,
      debounceMs: 1,
    });

    await leaving;

    expect(raw.removeChannel).not.toHaveBeenCalled();
    expect(raw.channel).toHaveBeenCalledOnce();

    await second.ready;
    emit("bsb:t:public.notes");
    await wait(10);

    expect(onChange).toHaveBeenCalledOnce();

    await second.unsubscribe();

    expect(raw.removeChannel).toHaveBeenCalledOnce();
  });

  it("refetches once after the channel rejoins", async () => {
    const { client, status } = fakeClient();
    const onChange = vi.fn();

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      debounceMs: 1,
    });

    await live.ready;
    await wait(5);

    expect(onChange).not.toHaveBeenCalled();

    status("bsb:t:public.notes", "CHANNEL_ERROR");
    status("bsb:t:public.notes", "SUBSCRIBED");
    await wait(10);

    expect(onChange).toHaveBeenCalledExactlyOnceWith(["notes"]);

    await live.unsubscribe();
  });
});

describe("liveCount", () => {
  const spec = typed.spec.notes.count();

  it("counts now, then after each debounced change, and keeps the count on errors", async () => {
    const { client, emit } = fakeClient();

    const answers = [
      AsyncResult.ok(1),
      AsyncResult.ok(2),
      AsyncResult.err(dbError("network", "offline")),
    ];

    const run = vi.fn(() => answers.shift() ?? AsyncResult.ok(0));
    const counts: number[] = [];
    const errors: string[] = [];

    const live = liveCount(betterSupabase, client, { $run: run }, spec, {
      debounceMs: 1,
      onCount: (count) => counts.push(count),
      onError: (error) => errors.push(error.kind),
    });

    await live.ready;
    await wait(5);

    expect(counts).toEqual([1]);

    emit("bsb:t:public.notes");
    emit("bsb:t:public.notes");
    await wait(10);

    expect(counts).toEqual([1, 2]);
    expect(run).toHaveBeenCalledTimes(2);

    emit("bsb:t:public.notes");
    await wait(10);

    expect(errors).toEqual(["network"]);

    await live.unsubscribe();
  });

  it("skips the first count with immediate: false and drops stale answers", async () => {
    const { client, emit } = fakeClient();
    let release: (value: number) => void = () => undefined;

    const slow = new Promise<number>((resolve) => {
      release = resolve;
    });

    const run = vi
      .fn()
      .mockReturnValueOnce(
        AsyncResult.from(async () => ({
          ok: true,
          data: await slow,
          error: null,
        })),
      )
      .mockReturnValueOnce(AsyncResult.ok(7));

    const counts: number[] = [];

    const live = liveCount(betterSupabase, client, { $run: run }, spec, {
      immediate: false,
      debounceMs: 1,
      onCount: (count) => counts.push(count),
    });

    await live.ready;

    expect(run).not.toHaveBeenCalled();

    emit("bsb:t:public.notes");
    await wait(5);
    emit("bsb:t:public.notes");
    await wait(5);
    release(3);
    await wait(5);

    expect(counts).toEqual([7]);

    await live.unsubscribe();
  });

  it("passes tenant, debounce and status through, and ignores answers after dispose", async () => {
    const { client, raw, emit } = fakeClient();
    let release: (value: number) => void = () => undefined;

    const run = vi.fn(() =>
      AsyncResult.from(async () => ({
        ok: true as const,
        data: await new Promise<number>((resolve) => {
          release = resolve;
        }),
        error: null,
      })),
    );

    const counts: number[] = [];
    const statuses: string[] = [];
    {
      using live = liveCount(
        betterSupabase,
        client,
        { $run: run },
        typed.spec.customers.count(),
        {
          tenant: "o1",
          debounceMs: 1,
          onCount: (count) => counts.push(count),
          onStatus: (status) => statuses.push(status),
        },
      );

      await live.ready;

      expect(raw.channel).toHaveBeenCalledWith("bsb:t:public.customers:o1", {
        config: { private: true },
      });
    }

    release(4);
    await wait(5);
    emit("bsb:t:public.customers:o1");
    await wait(5);

    expect(run).toHaveBeenCalledOnce();
    expect(counts).toEqual([]);
    expect(statuses).toEqual(["joining", "subscribed", "closed"]);
  });

  it("drops errors without onError", async () => {
    const { client } = fakeClient();
    const run = vi.fn(() => AsyncResult.err(dbError("network", "offline")));
    const onCount = vi.fn();

    const live = liveCount(betterSupabase, client, { $run: run }, spec, {
      onCount,
    });

    await live.ready;
    await wait(1);

    expect(run).toHaveBeenCalledOnce();
    expect(onCount).not.toHaveBeenCalled();

    await live.unsubscribe();
  });
});

describe("realtimeChanges", () => {
  it("follows every realtime table, scoped to the current tenant", async () => {
    const { client, raw, emit } = fakeClient();
    let tenant = "o1";

    const changes = realtimeChanges(betterSupabase, client, {
      tenant: () => tenant,
      debounceMs: 0,
      lingerMs: 0,
    });

    const onChange = vi.fn();
    const stop = changes.subscribe(onChange);

    expect(raw.channel.mock.calls.map(([topic]) => topic)).toEqual([
      "bsb:t:public.customers:o1",
      "bsb:t:public.notes",
    ]);

    await wait(1);
    onChange.mockClear();
    emit("bsb:t:public.customers:o1");
    await wait(5);

    expect(onChange).toHaveBeenCalledWith(["customers"]);

    stop();
    await wait(5);

    expect(raw.removeChannel).toHaveBeenCalledTimes(2);

    tenant = "o2";
    const again = changes.subscribe(vi.fn());

    expect(raw.channel).toHaveBeenLastCalledWith(
      "bsb:t:public.notes",
      expect.anything(),
    );
    expect(raw.channel.mock.calls.map(([topic]) => topic)).toContain(
      "bsb:t:public.customers:o2",
    );

    again();
  });

  it("follows only the listed tables", () => {
    const { client, raw } = fakeClient();

    const stop = realtimeChanges(betterSupabase, client, {
      tables: ["notes"],
      user: "u1",
    }).subscribe(vi.fn());

    expect(raw.channel).toHaveBeenCalledOnce();

    stop();
  });
});

/** A channel fake with a join payload and `system` events, for replay. */
function replayClient() {
  const broadcast = new Map<string, (message: unknown) => void>();
  const system = new Map<string, (payload: unknown) => void>();
  const callbacks = new Map<string, (status: string) => void>();
  const payloads = new Map<string, Record<string, unknown>>();

  const client = {
    channel: vi.fn((topic: string, options: { config: unknown }) => {
      payloads.set(topic, { config: options.config });

      const channel = {
        topic,
        joinPush: { payload: () => payloads.get(topic) },
        updateJoinPayload: (next: Record<string, unknown>) => {
          payloads.set(topic, { ...payloads.get(topic), ...next });
        },
        on: (
          type: string,
          _filter: unknown,
          listener: (message: unknown) => void,
        ) => {
          (type === "system" ? system : broadcast).set(topic, listener);

          return channel;
        },
        subscribe: (callback: (status: string) => void) => {
          callbacks.set(topic, callback);
          queueMicrotask(() => {
            callback("SUBSCRIBED");
          });

          return channel;
        },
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
    // SAFETY: liveQuery calls only these members.
    client: client as unknown as RealtimeClient,
    raw: client,
    send: (topic: string, meta?: { id: string; replayed?: boolean }) =>
      broadcast.get(topic)?.({
        type: "broadcast",
        event: "change",
        payload: {},
        ...(meta ? { meta } : {}),
      }),
    system: (topic: string, status: string) =>
      system.get(topic)?.({ extension: "system", status }),
    status: (topic: string, value: string) => callbacks.get(topic)?.(value),
    payload: (topic: string) => payloads.get(topic),
  };
}

const token = (sub: string) =>
  `x.${Buffer.from(JSON.stringify({ sub })).toString("base64url")}.y`;

describe("liveQuery replay", () => {
  const topic = "bsb:t:public.notes";

  it("waits for replayed changes instead of refetching on a rejoin", async () => {
    const { client, send, status, payload } = replayClient();
    const onChange = vi.fn();

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      debounceMs: 0,
      lingerMs: 0,
    });

    await live.ready;
    send(topic, { id: "m1" });
    await wait(2);

    expect(onChange).toHaveBeenCalledOnce();

    status(topic, "CHANNEL_ERROR");

    expect(payload(topic)).toMatchObject({
      config: { broadcast: { replay: { limit: 25 } } },
    });

    status(topic, "SUBSCRIBED");
    await wait(2);

    expect(onChange).toHaveBeenCalledOnce();

    // A copy of a change already handled is dropped; a missed one refetches.
    send(topic, { id: "m1", replayed: true });
    await wait(2);

    expect(onChange).toHaveBeenCalledOnce();

    send(topic, { id: "m2", replayed: true });
    await wait(2);

    expect(onChange).toHaveBeenCalledTimes(2);

    await live.unsubscribe();
  });

  it("refetches on a rejoin with replay off", async () => {
    const { client, status } = replayClient();
    const onChange = vi.fn();

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange,
      debounceMs: 0,
      lingerMs: 0,
      replay: false,
    });

    await live.ready;
    status(topic, "CHANNEL_ERROR");
    status(topic, "SUBSCRIBED");
    await wait(2);

    expect(onChange).toHaveBeenCalledExactlyOnceWith(["notes"]);

    await live.unsubscribe();
  });

  it("waits for replication_ready before ready, or the timeout", async () => {
    const { client, raw, system } = replayClient();
    let resolved = false;

    const live = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
      replicationReady: 1000,
    });

    void live.ready.then(() => {
      resolved = true;

      return true;
    });

    expect(raw.channel).toHaveBeenCalledWith(topic, {
      config: { private: true, broadcast: { replication_ready: true } },
    });

    await wait(5);

    expect(resolved).toBe(false);

    system(topic, "ok");
    await live.ready;
    await live.unsubscribe();

    const failing = replayClient();

    const refused = liveQuery(betterSupabase, failing.client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
      replicationReady: 1000,
    });

    await wait(2);
    failing.system(topic, "pending");
    failing.system(topic, "error");
    await refused.ready;
    await refused.unsubscribe();

    const { client: silent } = replayClient();

    const timed = liveQuery(betterSupabase, silent, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
      replicationReady: 5,
    });

    await timed.ready;
    await timed.unsubscribe();
  });
});

describe("liveQuery linger", () => {
  it("keeps the channel through a remount and leaves after the linger", async () => {
    vi.useFakeTimers();

    try {
      const { client, raw } = replayClient();

      const first = liveQuery(betterSupabase, client, ["notes"], {
        onChange: vi.fn(),
        lingerMs: 1000,
      });

      await vi.advanceTimersByTimeAsync(0);
      await first.unsubscribe();
      await vi.advanceTimersByTimeAsync(500);

      expect(raw.removeChannel).not.toHaveBeenCalled();

      const second = liveQuery(betterSupabase, client, ["notes"], {
        onChange: vi.fn(),
        lingerMs: 1000,
      });

      await vi.advanceTimersByTimeAsync(1000);

      expect(raw.channel).toHaveBeenCalledOnce();
      expect(raw.removeChannel).not.toHaveBeenCalled();

      await second.unsubscribe();
      await vi.advanceTimersByTimeAsync(1000);

      expect(raw.removeChannel).toHaveBeenCalledOnce();
    } finally {
      vi.useRealTimers();
    }
  });

  it("joins again for another user instead of reusing a lingering channel", async () => {
    const { client, raw } = replayClient();
    raw.realtime.accessTokenValue = token("u1");

    const first = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 1000,
    });

    await first.ready;
    await first.unsubscribe();
    raw.realtime.accessTokenValue = token("u2");

    const second = liveQuery(betterSupabase, client, ["notes"], {
      onChange: vi.fn(),
      lingerMs: 0,
    });

    expect(raw.removeChannel).toHaveBeenCalledOnce();
    expect(raw.channel).toHaveBeenCalledTimes(2);

    await second.ready;
    await second.unsubscribe();
  });
});
