import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expect, it } from "vitest";

import {
  joinNeedsAuth,
  memoizeRealtimeToken,
  refreshRealtimeAuth,
  supabaseJsVersion,
} from "../../src/realtime/auth.ts";

const clientWith = (realtime: object) => {
  const calls: unknown[] = [];

  const client = {
    realtime: Object.assign(realtime, {
      setAuth: (token?: string) => {
        calls.push(token);

        return Promise.resolve();
      },
    }),
  } as unknown as Pick<SupabaseClient, "realtime">;

  return { client, calls };
};

describe("refreshRealtimeAuth", () => {
  it("keeps a token the app set, and refreshes a session token", async () => {
    let manual = true;

    const { client, calls } = clientWith({
      _isManualToken() {
        return manual;
      },
    });

    await refreshRealtimeAuth(client);
    expect(calls).toEqual([]);
    manual = false;
    await refreshRealtimeAuth(client);
    expect(calls).toEqual([undefined]);
  });

  it("refreshes on a realtime-js without the check", async () => {
    const { client, calls } = clientWith({});
    await refreshRealtimeAuth(client);
    const odd = clientWith({ _isManualToken: "yes" });
    await refreshRealtimeAuth(odd.client);
    expect([...calls, ...odd.calls]).toEqual([undefined, undefined]);
  });
});

describe("joinNeedsAuth", () => {
  it("waits until a fixed release is named and reached", () => {
    expect(joinNeedsAuth("2.120.0")).toBe(true);
    expect(joinNeedsAuth("2.130.0", "2.130.0")).toBe(false);
    expect(joinNeedsAuth("2.131.2", "2.130.0")).toBe(false);
    expect(joinNeedsAuth("2.129.9", "2.130.0")).toBe(true);
    expect(joinNeedsAuth(undefined, "2.130.0")).toBe(true);
  });

  it("reads the supabase-js version from X-Client-Info", () => {
    expect(
      supabaseJsVersion({
        headers: { "X-Client-Info": "supabase-js-node/2.120.0; runtime=node" },
      }),
    ).toBe("2.120.0");
    expect(
      supabaseJsVersion({
        headers: { "X-Client-Info": "supabase-js/2.121.1" },
      }),
    ).toBe("2.121.1");
    expect(supabaseJsVersion({})).toBeUndefined();
  });
});

describe("memoizeRealtimeToken", () => {
  function realtimeWith(token: () => string | null) {
    const reads = { count: 0 };
    const setAuths: unknown[] = [];

    const realtime = {
      accessTokenValue: null as string | null,
      accessToken: async () => {
        reads.count += 1;

        return token();
      },
      setAuth: async (value?: string) => {
        setAuths.push(value);
        realtime.accessTokenValue = await realtime.accessToken();
      },
    };

    return { realtime, reads, setAuths };
  }

  it("answers many calls with one read inside the window", async () => {
    let clock = 0;
    const { realtime, reads } = realtimeWith(() => "t1");
    // SAFETY: the realtime fake has the members the memo reads.
    const client = { realtime } as unknown as Pick<SupabaseClient, "realtime">;

    memoizeRealtimeToken(client, { now: () => clock });
    memoizeRealtimeToken(client, { now: () => clock });

    const tokens = await Promise.all(
      Array.from({ length: 100 }, () => client.realtime.accessToken!()),
    );

    await client.realtime.accessToken!();
    expect(new Set(tokens)).toEqual(new Set(["t1"]));
    expect(reads.count).toBe(1);

    clock = 1000;
    await client.realtime.accessToken!();
    expect(reads.count).toBe(2);
  });

  it("reads again once realtime holds another token", async () => {
    let token = "t1";
    const { realtime, reads } = realtimeWith(() => token);
    // SAFETY: the realtime fake has the members the memo reads.
    const client = { realtime } as unknown as Pick<SupabaseClient, "realtime">;

    memoizeRealtimeToken(client, { now: () => 0 });
    await client.realtime.accessToken!();
    token = "t2";
    realtime.accessTokenValue = "t2";
    expect(await client.realtime.accessToken!()).toBe("t2");
    expect(reads.count).toBe(2);
  });

  it("forgets the token on an auth event and sets it again", async () => {
    let token: string | null = "t1";
    let listener: (() => void) | undefined;
    const { realtime, reads, setAuths } = realtimeWith(() => token);

    // SAFETY: the client fake has the members the memo reads.
    const client = {
      realtime,
      auth: {
        onAuthStateChange: (callback: () => void) => {
          listener = callback;
        },
      },
    } as unknown as Pick<SupabaseClient, "realtime">;

    memoizeRealtimeToken(client, { now: () => 0 });
    await realtime.setAuth();
    expect(realtime.accessTokenValue).toBe("t1");

    token = null;
    listener?.();
    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });
    expect(setAuths).toHaveLength(2);
    expect(realtime.accessTokenValue).toBeNull();
    expect(reads.count).toBe(2);
  });

  it("leaves a client built with accessToken without an auth listener", () => {
    const { realtime } = realtimeWith(() => "t1");

    const client = {
      realtime,
      accessToken: async () => "t1",
      get auth(): never {
        throw new Error("auth is not available");
      },
    };

    // SAFETY: the client fake has the members the memo reads.
    expect(() => {
      memoizeRealtimeToken(
        client as unknown as Pick<SupabaseClient, "realtime">,
      );
    }).not.toThrow();
  });
});
