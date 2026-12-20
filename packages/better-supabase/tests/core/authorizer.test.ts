import { describe, expect, it } from "vitest";

import type {
  AuthorizationRequest,
  Authorizer,
  AuthorizerRuntime,
} from "../../src/core/authorizer.ts";

import {
  bindAuthorizer,
  checkPermission,
  isRequestMemo,
  outcomesOf,
  outcomesOfMany,
  requestMemo,
  requestOf,
  runtimeOfContext,
} from "../../src/core/authorizer.ts";
import { FAN_OUT_LIMIT } from "../../src/core/map-limit.ts";

const USER = "11111111-1111-4111-8111-111111111111";

const claims = {
  aal: "aal2",
  memberships: [{ tenant: "o1", role: "owner" }],
  roles: ["admin"],
};

describe("requestOf context", () => {
  it("adds the purpose, request id and approval, never to the subject", () => {
    const actor = { id: USER, kind: "user", role: "authenticated" } as const;
    const plain = requestOf({ actor, claims });

    const request = requestOf(
      { actor, claims, requestId: "req_1", approval: "apr_1" },
      { intent: "write", operation: "update" },
    );

    expect(request.context).toEqual({
      aal: "aal2",
      scopes: [],
      intent: "write",
      operation: "update",
      requestId: "req_1",
      approval: "apr_1",
    });
    expect(request.subject).toEqual(plain.subject);
  });

  it("sets untrusted only when true, and never exposes sessionKey in context", () => {
    const actor = { id: USER, kind: "user", role: "authenticated" } as const;

    const clean = requestOf(
      { actor, claims, sessionKey: `${USER}:sess-1:2` },
      { operation: "tool", intent: "write" },
    );

    expect(clean.context).toEqual({
      aal: "aal2",
      scopes: [],
      operation: "tool",
      intent: "write",
    });
    expect("untrusted" in clean.context).toBe(false);
    expect("sessionKey" in clean.context).toBe(false);

    const falsy = requestOf(
      { actor, claims },
      { operation: "tool", intent: "write" },
      { untrusted: false },
    );

    expect("untrusted" in falsy.context).toBe(false);

    const flagged = requestOf(
      { actor, claims },
      { operation: "tool", intent: "write" },
      { untrusted: true },
    );

    expect(flagged.context.untrusted).toBe(true);
  });
});

describe("runtimeOfContext", () => {
  it("reads memo and sessionKey when present, and returns undefined otherwise", () => {
    const memo = requestMemo();

    expect(runtimeOfContext(undefined)).toBeUndefined();
    expect(runtimeOfContext({})).toBeUndefined();
    expect(runtimeOfContext({ memo: "bad" as never })).toBeUndefined();
    expect(runtimeOfContext({ memo })).toEqual({ memo });
    expect(runtimeOfContext({ sessionKey: "u1:s1:1" })).toEqual({
      sessionKey: "u1:s1:1",
    });
    expect(runtimeOfContext({ memo, sessionKey: "u1:s1:1" })).toEqual({
      memo,
      sessionKey: "u1:s1:1",
    });
  });
});

describe("requestOf claims", () => {
  it("passes the verified claims of a user actor", () => {
    const { subject } = requestOf({
      actor: { id: USER, kind: "user", role: "authenticated" },
      claims,
    });

    expect(subject.type).toBe("user");
    expect(subject.properties).toEqual({ role: "authenticated", claims });
  });

  it("keeps the user as the subject and the delegated client as the actor", () => {
    const delegated = {
      ...claims,
      client_id: "client-1",
      act: { sub: "agent-1" },
    };

    const { subject, context } = requestOf({
      actor: { id: USER, kind: "user" },
      claims: delegated,
    });

    expect(subject).toMatchObject({ type: "user", id: USER });
    expect(subject.properties?.["claims"]).toEqual(delegated);
    expect(context.actor).toEqual({
      kind: "oauth-client",
      id: "agent-1",
      clientId: "client-1",
      chain: { sub: "agent-1" },
    });
  });

  it("names an agent actor and leaves the actor out when the user acts", () => {
    const agent = {
      ...claims,
      act: { kind: "agent", sub: "agent-7", tools: ["a"] },
    };

    expect(
      requestOf({ actor: { id: USER, kind: "user" }, claims: agent }).context
        .actor,
    ).toMatchObject({
      kind: "agent",
      id: "agent-7",
      tools: ["a"],
      readOnly: true,
    });
    expect(
      requestOf({ actor: { id: USER, kind: "user" }, claims }).context.actor,
    ).toBeUndefined();
    expect(
      requestOf(
        { actor: { id: USER, kind: "user" }, claims },
        {},
        { actor: { kind: "agent", id: "run-agent" } },
      ).context.actor,
    ).toEqual({ kind: "agent", id: "run-agent" });
  });

  it.each([
    [
      { kind: "agent", sub: "a1" },
      { tools: [], readOnly: true },
    ],
    [
      { kind: "agent", sub: "a1", tools: ["x", "y"], read_only: false },
      { tools: ["x", "y"], readOnly: false },
    ],
  ])("sends what the agent of %j is limited to", (act, limits) => {
    const { actor } = requestOf({
      actor: { id: USER, kind: "user" },
      claims: { ...claims, act },
    }).context;

    expect(actor).toMatchObject(limits);
    expect(Object.isFrozen(actor?.tools)).toBe(true);
  });

  it("sends no agent limits for another kind of actor", () => {
    const { actor } = requestOf({
      actor: { id: USER, kind: "user" },
      claims: { ...claims, act: { sub: "client-1" } },
    }).context;

    expect(actor).toMatchObject({ kind: "oauth-client" });
    expect(actor).not.toHaveProperty("tools");
    expect(actor).not.toHaveProperty("readOnly");
  });

  it("gives an anonymous caller no claims", () => {
    expect(requestOf(undefined).subject).toEqual({
      type: "anon",
      id: "anonymous",
    });
    expect(requestOf({ claims }).subject).toEqual({
      type: "anon",
      id: "anonymous",
    });
  });

  it("leaves out claims that are not an object", () => {
    const { subject } = requestOf({ actor: { id: USER, kind: "user" } });

    expect(subject.properties).toEqual({});
  });

  it("returns a read-only copy", () => {
    const context = { actor: { id: USER, kind: "user" as const }, claims };

    const copy = requestOf(context).subject.properties?.["claims"] as Record<
      string,
      unknown
    >;

    expect(copy).not.toBe(claims);
    expect(() => {
      copy["roles"] = ["owner"];
    }).toThrow(TypeError);

    const memberships = copy["memberships"] as Record<string, unknown>[];

    expect(() => {
      memberships[0]!["role"] = "guest";
    }).toThrow(TypeError);
    expect(context.claims).toEqual({
      aal: "aal2",
      memberships: [{ tenant: "o1", role: "owner" }],
      roles: ["admin"],
    });
  });
});

const versions = { evict: (): void => undefined };

const request: AuthorizationRequest = {
  subject: { type: "user", id: "u1" },
  action: "notes.read",
  resource: { type: "notes", id: "n1" },
  context: {},
};

function recording(): {
  readonly authorizer: Authorizer;
  readonly seen: (AuthorizerRuntime | undefined)[];
} {
  const seen: (AuthorizerRuntime | undefined)[] = [];

  return {
    seen,
    authorizer: {
      apiVersion: 1,
      name: "recording",
      key: (ref) => `key:${ref}`,
      forOperation: (table, operation) => `${table}.${operation}`,
      evaluate: (_request, runtime) => {
        seen.push(runtime);

        return { outcome: "granted" };
      },
      evaluations: (requests, runtime) => {
        seen.push(runtime);

        return Promise.resolve(
          requests.map(() => ({ outcome: "granted" as const })),
        );
      },
    },
  };
}

describe("requestMemo", () => {
  it("runs each key's load once and shares the promise", async () => {
    const memo = requestMemo();
    let loads = 0;

    const load = (): Promise<number> => {
      loads += 1;

      return Promise.resolve(loads);
    };

    const [first, second] = await Promise.all([
      memo.once("a", load),
      memo.once("a", load),
    ]);

    expect([first, second, loads]).toEqual([1, 1, 1]);
    await expect(memo.once("b", load)).resolves.toBe(2);
  });

  it("forgets a load that failed, so the next call retries", async () => {
    const memo = requestMemo();

    await expect(
      memo.once("a", () => Promise.reject(new Error("down"))),
    ).rejects.toThrow("down");
    await expect(memo.once("a", () => Promise.resolve("up"))).resolves.toBe(
      "up",
    );
  });

  it("is recognized by isRequestMemo", () => {
    expect(isRequestMemo(requestMemo())).toBe(true);
    expect(isRequestMemo({ once: "no" })).toBe(false);
    expect(isRequestMemo(null)).toBe(false);
  });
});

describe("bindAuthorizer", () => {
  it("returns the authorizer unchanged without versions", () => {
    const { authorizer } = recording();

    expect(bindAuthorizer(authorizer, {})).toBe(authorizer);

    const none: Authorizer | undefined = undefined;

    expect(
      bindAuthorizer<Authorizer | undefined>(none, { versions }),
    ).toBeUndefined();
  });

  it("merges the server's versions under each call's runtime", async () => {
    const { authorizer, seen } = recording();
    const bound = bindAuthorizer(authorizer, { versions });
    const memo = requestMemo();

    expect(bound.name).toBe("recording");
    expect(bound.key("notes.read")).toBe("key:notes.read");
    expect(bound.forOperation?.("notes", "select")).toBe("notes.select");

    await bound.evaluate(request);
    await bound.evaluate(request, { memo });
    await bound.evaluations?.([request], { memo });

    expect(seen).toEqual([
      { versions },
      { versions, memo },
      { versions, memo },
    ]);
  });

  it("merges a sessionKey-only runtime under each call", async () => {
    const { authorizer, seen } = recording();
    const bound = bindAuthorizer(authorizer, { sessionKey: "u1:s1:3" });
    const memo = requestMemo();

    expect(bound).not.toBe(authorizer);

    await bound.evaluate(request);
    await bound.evaluate(request, { memo });
    await bound.evaluations?.([request], { memo });

    expect(seen).toEqual([
      { sessionKey: "u1:s1:3" },
      { sessionKey: "u1:s1:3", memo },
      { sessionKey: "u1:s1:3", memo },
    ]);
  });

  it("leaves out the batch form when the authorizer has none", () => {
    const { authorizer } = recording();

    const single: Authorizer = {
      apiVersion: 1,
      name: authorizer.name,
      key: (ref) => authorizer.key(ref),
      evaluate: (call, runtime) => authorizer.evaluate(call, runtime),
    };

    const bound: Authorizer = bindAuthorizer<Authorizer>(single, { versions });

    expect("evaluations" in bound).toBe(false);
    expect("forOperation" in bound).toBe(false);
  });
});

describe("outcomesOf and outcomesOfMany without evaluations", () => {
  const counting = () => {
    const state = { inFlight: 0, peak: 0 };

    const authorizer: Authorizer = {
      apiVersion: 1,
      name: "slow",
      key: (ref) => ref,
      evaluate: async (request) => {
        state.inFlight += 1;
        state.peak = Math.max(state.peak, state.inFlight);
        await new Promise((resolve) => {
          setTimeout(resolve, 2);
        });
        state.inFlight -= 1;

        if (request.resource.id === "boom") {
          throw new Error("down");
        }

        return {
          outcome: Number(request.resource.id) % 2 === 0 ? "granted" : "denied",
        };
      },
    };

    return { authorizer, state };
  };

  const resources = Array.from({ length: 30 }, (_, index) => ({
    type: "customer",
    id: String(index),
  }));

  const expected = resources.map(({ id }) =>
    Number(id) % 2 === 0 ? "granted" : "denied",
  );

  it("evaluates at most FAN_OUT_LIMIT requests at once, in order", async () => {
    const one = counting();

    expect(await outcomesOf(one.authorizer, "p", resources, undefined)).toEqual(
      expected,
    );
    expect(one.state.peak).toBe(FAN_OUT_LIMIT);

    const many = counting();

    expect(
      await outcomesOfMany(
        many.authorizer,
        resources.map((resource) => ({ permission: "p", resource })),
        undefined,
      ),
    ).toEqual(expected);
    expect(many.state.peak).toBe(FAN_OUT_LIMIT);
  });

  it("still answers undefined for every request when one evaluation throws", async () => {
    const { authorizer } = counting();

    const failing = [
      ...resources.slice(0, 5),
      { type: "customer", id: "boom" },
    ];

    expect(await outcomesOf(authorizer, "p", failing, undefined)).toEqual(
      failing.map(() => undefined),
    );
  });
});

describe("checkPermission and outcomesOf fail closed", () => {
  const resource = { type: "customer", id: "c1" } as const;

  it("denies an unknown permission key", async () => {
    const result = await checkPermission({
      authorizer: {
        apiVersion: 1,
        name: "test",
        key: () => {
          throw new Error("unknown");
        },
        check: async () => ({ outcome: "granted" }),
        // SAFETY: the test authorizer implements the parts checkPermission reads.
      } as never,
      permission: "nope",
      resource,
    } as never);

    expect(result).toMatchObject({
      ok: false,
      error: { code: "PERMISSION_DENIED" },
    });
  });

  it("answers undefined without an authorizer, without resources or on a throw", async () => {
    expect(await outcomesOf(undefined, "p", [resource], undefined)).toEqual([
      undefined,
    ]);

    // SAFETY: only the members outcomesOf reads.
    const authorizer = {
      apiVersion: 1,
      name: "test",
      key: (permission: string) => permission,
      check: async () => ({ outcome: "granted" }),
      checkMany: async () => {
        throw new Error("down");
      },
    } as never;

    expect(await outcomesOf(authorizer, "p", [], undefined)).toEqual([]);
    expect(await outcomesOf(authorizer, "p", [resource], undefined)).toEqual([
      undefined,
    ]);
  });

  it("passes untrusted: true through checkPermission and outcomesOfMany, and omits it otherwise", async () => {
    const requests: AuthorizationRequest[] = [];

    const authorizer: Authorizer = {
      apiVersion: 1,
      name: "capture",
      key: (ref) => ref,
      evaluate: (req) => {
        requests.push(req);

        return { outcome: "granted" };
      },
      evaluations: (reqs) => {
        requests.push(...reqs);

        return Promise.resolve(
          reqs.map(() => ({ outcome: "granted" as const })),
        );
      },
    };

    await checkPermission({
      authorizer,
      permission: "email.send",
      resource,
      context: undefined,
      untrusted: true,
    });
    await checkPermission({
      authorizer,
      permission: "email.send",
      resource,
      context: undefined,
    });
    await outcomesOfMany(
      authorizer,
      [
        { permission: "email.send", resource, untrusted: true },
        { permission: "docs.read", resource },
      ],
      undefined,
    );

    expect(requests[0]?.context.untrusted).toBe(true);
    expect("untrusted" in (requests[1]?.context ?? {})).toBe(false);
    expect(requests[2]?.context.untrusted).toBe(true);
    expect("untrusted" in (requests[3]?.context ?? {})).toBe(false);
  });
});
