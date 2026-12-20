import type { AuthChangeEvent, Session } from "@supabase/supabase-js";

import { afterEach, describe, expect, it, vi } from "vitest";

import type { AuthIdentityEvent } from "../../src/next/client/auth-identity.ts";

import { createAuthStore } from "../../src/client/auth-store.ts";
import { watchAuthIdentity } from "../../src/next/client/auth-identity.ts";

function base64url(text: string): string {
  return btoa(text)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

function token(payload: unknown): string {
  return `${base64url('{"alg":"none"}')}.${base64url(JSON.stringify(payload))}.sig`;
}

function session(accessToken: string, id: string): Session {
  // SAFETY: the store reads only access_token and the user's id, email and role.
  return { access_token: accessToken, user: { id } } as unknown as Session;
}

type Listener = (event: AuthChangeEvent, session: Session | null) => void;

function fakeAuth(stored: () => Session | null = () => null) {
  let emit: Listener = () => undefined;
  const unsubscribe = vi.fn();

  const auth = {
    onAuthStateChange: (callback: Listener) => {
      emit = callback;

      return { data: { subscription: { unsubscribe } } };
    },
    getSession: vi.fn(async () => ({
      data: { session: stored() },
      error: null,
    })),
  };

  return {
    // SAFETY: the store reads onAuthStateChange and getSession from it.
    auth: auth as unknown as Parameters<typeof createAuthStore>[0] &
      typeof auth,
    unsubscribe,
    emit: (event: AuthChangeEvent, value: Session | null) => {
      emit(event, value);
    },
  };
}

const flush = async () => {
  for (let round = 0; round < 3; round += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });
  }
};

function fakeDocument() {
  return Object.assign(new EventTarget(), { visibilityState: "visible" });
}

describe("createAuthStore", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  const first = token({ sub: "u1", role: "authenticated", exp: 1 });
  const refreshed = token({ sub: "u1", role: "authenticated", exp: 2 });

  it("starts loading and notifies only when the caller or claims change", () => {
    const { auth, emit } = fakeAuth();
    const store = createAuthStore(auth, { watchStorage: false });
    const seen: string[] = [];

    store.subscribe(() => {
      seen.push(store.current().status);
    });

    expect(store.current().status).toBe("loading");

    emit("INITIAL_SESSION", session(first, "u1"));
    emit("TOKEN_REFRESHED", session(refreshed, "u1"));
    emit("SIGNED_OUT", null);

    expect(seen).toEqual(["signed-in", "signed-out"]);
  });

  it("keeps the last access token through a refresh and after a sign-out", () => {
    const { auth, emit } = fakeAuth();
    const store = createAuthStore(auth, { watchStorage: false });

    expect(store.lastAccessToken()).toBeNull();

    emit("INITIAL_SESSION", session(first, "u1"));
    emit("TOKEN_REFRESHED", session(refreshed, "u1"));

    expect(store.lastAccessToken()).toBe(refreshed);

    emit("SIGNED_OUT", null);

    expect(store.lastAccessToken()).toBe(refreshed);
  });

  it("hands the ended session's token to watchAuthIdentity on sign-out", () => {
    const { auth, emit } = fakeAuth();
    const store = createAuthStore(auth, { watchStorage: false });
    const events: AuthIdentityEvent[] = [];

    watchAuthIdentity(store, (event) => events.push(event));
    emit("INITIAL_SESSION", session(first, "u1"));
    emit("TOKEN_REFRESHED", session(refreshed, "u1"));
    emit("SIGNED_OUT", null);
    emit("SIGNED_IN", session(token({ sub: "u2" }), "u2"));

    expect(events).toEqual([
      {
        change: "signed_out",
        userId: null,
        previousUserId: "u1",
        endedAccessToken: refreshed,
      },
      { change: "signed_in", userId: "u2", previousUserId: null },
    ]);
  });

  it("reads the stored session again when the tab becomes visible", async () => {
    const doc = fakeDocument();
    vi.stubGlobal("document", doc);
    let stored: Session | null = session(first, "u1");
    const { auth, unsubscribe } = fakeAuth(() => stored);
    const store = createAuthStore(auth);
    const seen: (string | null)[] = [];

    store.subscribe(() => {
      seen.push(store.current().user?.id ?? null);
    });

    doc.dispatchEvent(new Event("visibilitychange"));
    await flush();
    stored = null;
    doc.dispatchEvent(new Event("visibilitychange"));
    await flush();

    expect(seen).toEqual(["u1", null]);

    store.dispose();
    doc.dispatchEvent(new Event("visibilitychange"));
    await flush();

    expect(auth.getSession).toHaveBeenCalledTimes(2);
    expect(unsubscribe).toHaveBeenCalledOnce();
  });

  it("stays off the document with watchStorage false", async () => {
    const doc = fakeDocument();
    vi.stubGlobal("document", doc);
    const { auth } = fakeAuth(() => session(first, "u1"));

    createAuthStore(auth, { watchStorage: false });
    doc.dispatchEvent(new Event("visibilitychange"));
    await flush();

    expect(auth.getSession).not.toHaveBeenCalled();
  });
});
