import { describe, expect, it } from "vitest";

import type { AuthIdentityEvent } from "../../../src/next/client/auth-identity.ts";
import type { UserChangeSource } from "../../../src/query/user-change.ts";

import { watchAuthIdentity } from "../../../src/next/client/auth-identity.ts";

type Snapshot = ReturnType<UserChangeSource["current"]>;

function fakeAuth(initial: Snapshot) {
  let snapshot = initial;
  const listeners = new Set<() => void>();

  const auth: UserChangeSource = {
    current: () => snapshot,
    subscribe: (listener) => {
      listeners.add(listener);

      return () => {
        listeners.delete(listener);
      };
    },
  };

  return {
    auth,
    set: (next: Snapshot) => {
      snapshot = next;

      for (const listener of listeners) {
        listener();
      }
    },
  };
}

const LOADING: Snapshot = { status: "loading", user: null, claims: null };
const OUT: Snapshot = { status: "signed-out", user: null, claims: null };

const user = (id: string, claims: Record<string, unknown> = {}): Snapshot => ({
  status: "signed-in",
  user: { id },
  claims: { sub: id, ...claims },
});

describe("watchAuthIdentity", () => {
  it("reports user, sign-in, sign-out and claims changes, not refreshes", () => {
    const { auth, set } = fakeAuth(LOADING);
    const events: AuthIdentityEvent[] = [];
    const stop = watchAuthIdentity(auth, (event) => events.push(event));

    set(user("u1", { exp: 1 }));
    set(user("u1", { exp: 2 }));
    set(user("u1", { exp: 3, tenant_id: "o2" }));
    set(user("u2"));
    set(OUT);
    set(user("u3"));
    stop();
    set(OUT);

    expect(events.map((event) => event.change)).toEqual([
      "claims_changed",
      "user_changed",
      "signed_out",
      "signed_in",
    ]);
    expect(events[1]).toEqual({
      change: "user_changed",
      userId: "u2",
      previousUserId: "u1",
    });
  });

  it("compares the first read with the user the server rendered for", () => {
    const { auth, set } = fakeAuth(LOADING);
    const events: AuthIdentityEvent[] = [];

    watchAuthIdentity(auth, (event) => events.push(event), {
      initialUserId: "u1",
    });

    set(user("u1", { role: "admin" }));

    expect(events).toEqual([]);

    set(user("u1", { role: "member" }));

    expect(events.map((event) => event.change)).toEqual(["claims_changed"]);

    const other = fakeAuth(user("u2"));
    const seen: AuthIdentityEvent[] = [];

    watchAuthIdentity(other.auth, (event) => seen.push(event), {
      initialUserId: "u1",
    });

    expect(seen).toEqual([
      { change: "user_changed", userId: "u2", previousUserId: "u1" },
    ]);
  });
});
