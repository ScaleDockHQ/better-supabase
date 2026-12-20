import type * as ReactModule from "react";

import { beforeEach, describe, expect, it, vi } from "vitest";

import type { UserChangeSource } from "../../src/query/user-change.ts";

import {
  useAuthRouter,
  useSessionChange,
  useSessionWatch,
} from "../../src/next/client/index.ts";

const mocks = vi.hoisted(() => ({
  push: vi.fn<(href: string) => void>(),
  refresh: vi.fn<() => void>(),
}));

vi.mock("next/navigation.js", () => ({
  useRouter: () => ({ push: mocks.push, refresh: mocks.refresh }),
}));

const effects = vi.hoisted(() => ({
  cleanups: [] as (() => void)[],
  states: [] as unknown[],
}));

vi.mock("react", async (original) => ({
  ...(await original<typeof ReactModule>()),
  useCallback: <T>(fn: T): T => fn,
  useRef: <T>(current: T) => ({ current }),
  useState: <T>(initial: T) => [
    initial,
    (next: T) => {
      effects.states.push(next);
    },
  ],
  useEffect: (effect: () => (() => void) | undefined) => {
    const cleanup = effect();

    if (cleanup) {
      effects.cleanups.push(cleanup);
    }
  },
  useLayoutEffect: (effect: () => void) => {
    effect();
  },
  // This mock renders once, so the callback it gets is the latest one.
  useEffectEvent: <T>(fn: T): T => fn,
}));

describe("useSessionChange", () => {
  beforeEach(() => {
    mocks.push.mockClear();
    mocks.refresh.mockClear();
  });

  it("expires the cache, navigates, then refreshes", async () => {
    const changed = vi.fn(async () => undefined);
    const go = useSessionChange(changed);
    await go("/login");

    expect(changed).toHaveBeenCalledOnce();
    expect(mocks.push).toHaveBeenCalledWith("/login");
    expect(mocks.refresh).toHaveBeenCalledOnce();
  });

  it("refreshes without navigating when no href is passed", async () => {
    const go = useSessionChange(async () => undefined);
    await go();

    expect(mocks.push).not.toHaveBeenCalled();
    expect(mocks.refresh).toHaveBeenCalledOnce();
  });

  it("uses a passed router for locale-aware push", async () => {
    const push = vi.fn<(href: string) => void>();
    const refresh = vi.fn<() => void>();
    const go = useSessionChange(async () => undefined, { push, refresh });
    await go("/nl");

    expect(push).toHaveBeenCalledWith("/nl");
    expect(refresh).toHaveBeenCalledOnce();
    expect(mocks.push).not.toHaveBeenCalled();
  });

  it("refreshes the token before the change when asked", async () => {
    const order: string[] = [];

    const refreshSession = vi.fn(async () => {
      order.push("token");

      return { error: null };
    });

    const go = useSessionChange(
      async () => {
        order.push("changed");
      },
      undefined,
      { refreshToken: { auth: { refreshSession } } },
    );

    await go("/en");

    expect(order).toEqual(["token", "changed"]);
    expect(mocks.refresh).toHaveBeenCalledOnce();

    const failing = useSessionChange(async () => undefined, undefined, {
      refreshToken: {
        auth: { refreshSession: async () => ({ error: new Error("expired") }) },
      },
    });

    await expect(failing()).rejects.toThrow("expired");
  });
});

describe("useSessionWatch", () => {
  const active = (fingerprint: string) => ({
    status: "active",
    userId: "u1",
    fingerprint,
    expiresAt: null,
    support: null,
  });

  const flush = () =>
    new Promise((resolve) => {
      setTimeout(resolve, 0);
    });

  beforeEach(() => {
    mocks.refresh.mockClear();
    effects.cleanups.length = 0;
    effects.states.length = 0;
  });

  it("refreshes the router when the claims change and reports each answer", async () => {
    const fetch = vi.fn(async () => Response.json(active("f2")));

    useSessionWatch({
      fetch,
      fingerprint: "f1",
      intervalMs: 0,
      channel: false,
    });
    await flush();

    expect(mocks.refresh).toHaveBeenCalledOnce();
    expect(effects.states).toEqual([active("f2")]);

    for (const cleanup of effects.cleanups) {
      cleanup();
    }
  });

  it("hands changes to onChange and stays off when disabled", async () => {
    const onChange = vi.fn();

    const fetch = vi.fn(async () =>
      Response.json({ ...active("x"), status: "ended", fingerprint: null }),
    );

    useSessionWatch({
      fetch,
      onChange,
      fingerprint: "f1",
      intervalMs: 0,
      channel: false,
    });
    await flush();

    expect(onChange).toHaveBeenCalledWith(
      expect.objectContaining({ reason: "ended", source: "check" }),
    );
    expect(mocks.refresh).not.toHaveBeenCalled();

    useSessionWatch({ fetch, enabled: false });

    expect(fetch).toHaveBeenCalledOnce();

    for (const cleanup of effects.cleanups) {
      cleanup();
    }
  });

  it("hands an ended session to onEnded and still refreshes on a claims change", async () => {
    const onEnded = vi.fn();

    const ended = vi.fn(async () =>
      Response.json({ ...active("x"), status: "ended", fingerprint: null }),
    );

    useSessionWatch({
      fetch: ended,
      onEnded,
      fingerprint: "f1",
      intervalMs: 0,
      channel: false,
    });
    await flush();

    const changed = vi.fn(async () => Response.json(active("f2")));

    useSessionWatch({
      fetch: changed,
      onEnded,
      fingerprint: "f1",
      intervalMs: 0,
      channel: false,
    });
    await flush();

    expect(onEnded).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ reason: "ended" }),
    );
    expect(mocks.refresh).toHaveBeenCalledOnce();

    for (const cleanup of effects.cleanups) {
      cleanup();
    }
  });

  it("loads the redirect, or the current page, when the session ends", async () => {
    const assign = vi.fn<(href: string) => void>();

    vi.stubGlobal("window", {
      location: { href: "https://app.test/notes", assign },
      addEventListener: () => undefined,
      removeEventListener: () => undefined,
    });

    const fetch = vi.fn(async (_url: string | URL | Request) =>
      Response.json({ ...active("x"), status: "banned", fingerprint: null }),
    );

    vi.stubGlobal("fetch", fetch);

    try {
      useSessionWatch({
        url: "/auth/status",
        redirect: "/sign-in",
        fingerprint: "f1",
        intervalMs: 0,
        channel: false,
      });
      await flush();

      useSessionWatch({ fingerprint: "f1", intervalMs: 0, channel: false });
      await flush();

      expect(fetch.mock.calls.map(([url]) => url)).toEqual([
        "/auth/status",
        "/api/session-status",
      ]);
      expect(assign.mock.calls).toEqual([
        ["/sign-in"],
        ["https://app.test/notes"],
      ]);
      expect(mocks.refresh).not.toHaveBeenCalled();
    } finally {
      for (const cleanup of effects.cleanups) {
        cleanup();
      }

      vi.unstubAllGlobals();
    }
  });
});

describe("useAuthRouter", () => {
  type Snapshot = ReturnType<UserChangeSource["current"]>;

  function fakeAuth(initial: Snapshot) {
    let snapshot = initial;
    const listeners = new Set<() => void>();

    return {
      auth: {
        current: () => snapshot,
        subscribe: (listener: () => void) => {
          listeners.add(listener);

          return () => {
            listeners.delete(listener);
          };
        },
      } satisfies UserChangeSource,
      set: (next: Snapshot) => {
        snapshot = next;

        for (const listener of listeners) {
          listener();
        }
      },
    };
  }

  const user = (id: string, role = "member"): Snapshot => ({
    status: "signed-in",
    user: { id },
    claims: { sub: id, role },
  });

  const OUT: Snapshot = { status: "signed-out", user: null, claims: null };

  beforeEach(() => {
    mocks.refresh.mockClear();
    effects.cleanups.length = 0;
  });

  it("refreshes for a sign-in or new claims and reloads for another user", () => {
    const assign = vi.fn();
    vi.stubGlobal("window", { location: { href: "/here", assign } });

    try {
      const { auth, set } = fakeAuth(OUT);
      useAuthRouter(auth);
      set(user("u1"));

      expect(mocks.refresh).toHaveBeenCalledOnce();

      set(user("u1", "admin"));

      expect(mocks.refresh).toHaveBeenCalledTimes(2);

      set(user("u2"));

      expect(assign).toHaveBeenLastCalledWith("/here");

      for (const cleanup of effects.cleanups) {
        cleanup();
      }

      const other = fakeAuth(user("u1"));
      useAuthRouter(other.auth, { redirect: "/sign-in", initialUserId: "u1" });
      other.set(OUT);

      expect(assign).toHaveBeenLastCalledWith("/sign-in");
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("hands changes to onChange and stays off when disabled", () => {
    const onChange = vi.fn();
    const { auth, set } = fakeAuth(user("u1"));
    useAuthRouter(auth, { onChange });
    set(user("u2"));

    expect(onChange).toHaveBeenCalledExactlyOnceWith({
      change: "user_changed",
      userId: "u2",
      previousUserId: "u1",
    });
    expect(mocks.refresh).not.toHaveBeenCalled();

    const off = fakeAuth(OUT);
    useAuthRouter(off.auth, { enabled: false, onChange });
    off.set(user("u3"));

    expect(onChange).toHaveBeenCalledOnce();
  });
});
