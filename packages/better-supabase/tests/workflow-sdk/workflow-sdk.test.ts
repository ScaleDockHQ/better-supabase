import { beforeEach, describe, expect, it, vi } from "vitest";

import type { OutboxEvent } from "../../src/blocks/outbox/outbox.ts";
import type { StartOnceRegistry } from "../../src/workflow-sdk/index.ts";

import { AsyncResult, ok } from "../../src/core/result.ts";

const start = vi.fn(
  async (_workflow: unknown, _args: unknown[], _options: unknown) => ({
    runId: "wrun_new",
  }),
);

const getRun = vi.fn((runId: string) => ({ runId }));

const getHookByToken = vi.fn(async (_token: string) => ({
  token: "t",
  runId: "wrun_1",
  metadata: Promise.resolve<unknown>({}),
}));

const listRuns = vi.fn(
  async (_params: unknown): Promise<{ data: { runId: string }[] }> => ({
    data: [],
  }),
);

const world = { analytics: { runs: { list: listRuns } } };

vi.mock("workflow/api", () => ({ start, getRun, getHookByToken }));

vi.mock("workflow/runtime", () => ({ getWorld: async () => world }));

vi.mock("workflow", () => ({ createHook: vi.fn(), sleep: vi.fn() }));

const {
  authorizeHook,
  contextAttributes,
  HookForbiddenError,
  hookMetadata,
  protectWebHandler,
  startChild,
  startFor,
  startOnce,
  WorkflowRunKeysMissingError,
  startOnEvent,
  workflowContext,
  workflowStarter,
} = await import("../../src/workflow-sdk/index.ts");

const user = { actor: { id: "u1", kind: "user" as const }, tenant: "t1" };
const approve = async (_id: string): Promise<void> => undefined;

beforeEach(() => {
  start.mockClear();
  listRuns.mockClear();
  listRuns.mockResolvedValue({ data: [] });
});

function event(overrides: Partial<OutboxEvent> = {}): OutboxEvent {
  return {
    position: 1,
    id: "e1",
    type: "invoice.paid",
    payload: { invoice: "i1" },
    source: null,
    subject: null,
    tenant: "t1",
    key: null,
    actorId: "u1",
    createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
    schemaVersion: 1,
    correlationId: "e1",
    ...overrides,
  };
}

describe("context", () => {
  it("keeps the actor and tenant and drops the claims", () => {
    expect(workflowContext({ ...user, claims: { secret: true } })).toEqual(
      user,
    );
    expect(contextAttributes(user)).toEqual({
      "bsb.tenant": "t1",
      "bsb.actor": "u1",
    });
    expect(
      contextAttributes({ actor: { id: "svc", kind: "service" } }),
    ).toEqual({});
    expect(hookMetadata(user, "invoice.approve")).toEqual({
      "bsb.tenant": "t1",
      "bsb.actor": "u1",
      "bsb.permission": "invoice.approve",
    });
    expect(hookMetadata({})).toEqual({});
  });

  it("keeps the delegation claims and the ticket", () => {
    const delegated = {
      ...user,
      claims: { client_id: "mcp", scope: "posts:read", email: "x@y.z" },
    };

    expect(workflowContext(delegated)).toEqual({
      ...user,
      claims: { client_id: "mcp", scope: "posts:read" },
    });
    expect(workflowContext(user, { ticket: "tk-1" })).toEqual({
      ...user,
      ticket: "tk-1",
    });
    expect(contextAttributes({ ...user, ticket: "tk-1" })).toEqual({
      "bsb.tenant": "t1",
      "bsb.actor": "u1",
      "bsb.ticket": "tk-1",
    });
    expect(() =>
      workflowContext({ ...user, claims: { act: { kind: "root", sub: "a" } } }),
    ).toThrow(TypeError);
  });
});

describe("startChild", () => {
  it("copies the context and the parent's subject to the child run", async () => {
    await startChild(user, approve, ["i1"], {
      parentSubject: { type: "deal", id: "d1" },
    });
    expect(start.mock.calls.at(-1)?.[2]).toEqual({
      attributes: {
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.subject": "deal/d1",
      },
    });
  });
});

describe("startFor", () => {
  it("starts with the context attributes and the key", async () => {
    const run = await startFor(user, approve, ["i1"], {
      idempotencyKey: "k1",
      attributes: { plan: "pro", "bsb.actor": "spoofed" },
    });

    expect(run.runId).toBe("wrun_new");
    expect(listRuns).toHaveBeenCalledWith({
      attributes: { "bsb.key": "k1", "bsb.tenant": "t1" },
      pagination: { limit: 1 },
    });
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        plan: "pro",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.key": "k1",
      },
    });
  });

  it("drops caller principal attributes and stores the subject", async () => {
    await startFor(user, approve, ["i1"], {
      attributes: { "bsb.principal_kind": "system", "bsb.principal": "x" },
      subject: { type: "deal", id: "d1" },
    });
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.subject": "deal/d1",
      },
    });
    await expect(
      startFor(user, approve, ["i1"], { subject: { type: "a/b", id: "1" } }),
    ).rejects.toThrow(TypeError);
  });

  it("stores the ticket as bsb.ticket", async () => {
    await startFor(user, approve, ["i1"], { ticket: "tk-1" });
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.ticket": "tk-1",
      },
    });
    await startFor({ ...user, ticket: "from-context" }, approve, ["i1"]);
    expect(start.mock.calls[1]?.[2]).toMatchObject({
      attributes: { "bsb.ticket": "from-context" },
    });
    await expect(
      startFor(user, approve, ["i1"], { ticket: "" }),
    ).rejects.toThrow(TypeError);
  });

  it("returns the run that already has the key", async () => {
    listRuns.mockResolvedValueOnce({ data: [{ runId: "wrun_old" }] });
    const run = await startFor(user, approve, ["i1"], { idempotencyKey: "k1" });
    expect(run.runId).toBe("wrun_old");
    expect(start).not.toHaveBeenCalled();
  });

  it("starts without a lookup when there is no key or no analytics", async () => {
    const other = { analytics: undefined } as never;
    await startFor({}, approve, ["i1"], { idempotencyKey: "k", world: other });
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: { "bsb.key": "k" },
      world: other,
    });
    await startFor({}, approve, ["i1"]);
    expect(listRuns).not.toHaveBeenCalled();
  });
});

function keyedWorld(
  claims: { claimed: boolean; runId: string | undefined }[],
): {
  world: never;
  runKeys: {
    claim: ReturnType<typeof vi.fn>;
    set: ReturnType<typeof vi.fn>;
    release: ReturnType<typeof vi.fn>;
  };
} {
  const runKeys = {
    claim: vi.fn(
      async () => claims.shift() ?? { claimed: false, runId: undefined },
    ),
    set: vi.fn(async () => undefined),
    release: vi.fn(async () => undefined),
  };

  return { world: { ...world, runKeys } as never, runKeys };
}

describe("run keys", () => {
  it("claims the key, starts, and records the run", async () => {
    const { world: keyed, runKeys } = keyedWorld([
      { claimed: true, runId: undefined },
    ]);

    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    expect(run.runId).toBe("wrun_new");
    expect(runKeys.claim).toHaveBeenCalledWith("k1");
    expect(runKeys.set).toHaveBeenCalledWith("k1", "wrun_new");
    expect(start).toHaveBeenCalledOnce();
  });

  it("returns the run a concurrent start recorded", async () => {
    const { world: keyed, runKeys } = keyedWorld([
      { claimed: false, runId: "wrun_first" },
    ]);

    const run = await startFor(user, approve, ["i1"], {
      idempotencyKey: "k1",
      world: keyed,
    });

    expect(run.runId).toBe("wrun_first");
    expect(start).not.toHaveBeenCalled();
    expect(runKeys.set).not.toHaveBeenCalled();
  });

  it("waits while another start holds the key", async () => {
    vi.useFakeTimers();

    const { world: keyed } = keyedWorld([
      { claimed: false, runId: undefined },
      { claimed: false, runId: "wrun_first" },
    ]);

    const pending = startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    await vi.advanceTimersByTimeAsync(300);
    expect((await pending).runId).toBe("wrun_first");
    vi.useRealTimers();
  });

  it("records a run that has the key as an attribute", async () => {
    listRuns.mockResolvedValueOnce({ data: [{ runId: "wrun_legacy" }] });

    const { world: keyed, runKeys } = keyedWorld([
      { claimed: true, runId: undefined },
    ]);

    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    expect(run.runId).toBe("wrun_legacy");
    expect(runKeys.set).toHaveBeenCalledWith("k1", "wrun_legacy");
    expect(start).not.toHaveBeenCalled();
  });

  it("releases the key when the start fails", async () => {
    start.mockRejectedValueOnce(new Error("down"));

    const { world: keyed, runKeys } = keyedWorld([
      { claimed: true, runId: undefined },
    ]);

    await expect(
      startOnce(user, approve, ["i1"], { key: "k1", world: keyed }),
    ).rejects.toThrow("down");
    expect(runKeys.release).toHaveBeenCalledWith("k1");
    expect(runKeys.set).not.toHaveBeenCalled();
  });

  it("refuses an empty or long key", () => {
    expect(() => startOnce(user, approve, ["i1"], { key: "" })).toThrow(
      TypeError,
    );
    expect(() =>
      startOnce(user, approve, ["i1"], { key: "k".repeat(501) }),
    ).toThrow(TypeError);
  });
});

describe("startOnce on a World with atomic start hooks", () => {
  const hookWorld = (retention = true) =>
    ({
      ...world,
      capabilities: {
        atomicStartHook: { active: true },
        ...(retention ? { hookRetention: { active: true } } : {}),
      },
    }) as never;

  it("claims the key with a start hook for the tenant", async () => {
    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
    });

    expect(run.runId).toBe("wrun_new");
    expect(listRuns).toHaveBeenCalledWith(
      expect.objectContaining({
        attributes: { "bsb.key": "k1", "bsb.tenant": "t1" },
      }),
    );
    expect(start.mock.lastCall?.[2]).toMatchObject({
      attributes: { "bsb.key": "k1" },
      experimental_hook: {
        token: 'bsb:once:["t1","k1"]',
        experimental_minRetention: 3_600_000,
      },
    });

    await startOnce({ ...user, tenant: "t2" }, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
      keyRetentionMs: 5000,
    });

    expect(start.mock.lastCall?.[2]).toMatchObject({
      experimental_hook: {
        token: 'bsb:once:["t2","k1"]',
        experimental_minRetention: 5000,
      },
    });
  });

  it("resolves to the run that owns the key", async () => {
    start.mockRejectedValueOnce(
      Object.assign(new Error("taken"), {
        name: "HookConflictError",
        kind: "start",
        conflictingRunId: "wrun_first",
      }),
    );

    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
    });

    expect(run.runId).toBe("wrun_first");
  });

  it("finds the run in the World after the hook let the key go", async () => {
    listRuns.mockResolvedValueOnce({ data: [{ runId: "wrun_done" }] });

    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
    });

    expect(run.runId).toBe("wrun_done");
    expect(start).not.toHaveBeenCalled();
  });

  it("keeps the caller's hook, and sets no retention the World lacks", async () => {
    await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
      hook: { token: "own" },
    });

    expect(start.mock.lastCall?.[2]).toMatchObject({
      experimental_hook: { token: "own" },
    });

    await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(false),
    });

    expect(start.mock.lastCall?.[2]).toMatchObject({
      experimental_hook: { token: 'bsb:once:["t1","k1"]' },
    });
    expect(start.mock.lastCall?.[2]).not.toHaveProperty(
      "experimental_hook.experimental_minRetention",
    );
  });

  it("refuses a retention that is not a positive whole number", () => {
    for (const keyRetentionMs of [0, -1, 1.5]) {
      expect(() =>
        startOnce(user, approve, ["i1"], { key: "k1", keyRetentionMs }),
      ).toThrow("a keyRetentionMs of 1 or more");
    }
  });
});

interface FakeRow {
  id: string;
  externalId: string;
  key: string;
  leased: boolean;
}

/** An in-memory run registry with the semantics of the module's functions. */
function fakeRegistry(): { registry: StartOnceRegistry; rows: FakeRow[] } {
  const rows: FakeRow[] = [];

  const wrap = <T>(value: T): AsyncResult<T> =>
    AsyncResult.from(async () => ok(value));

  const run = (row: FakeRow | undefined): never =>
    (row === undefined
      ? undefined
      : {
          id: row.id,
          engine: "workflow-sdk",
          externalId: row.externalId,
          idempotencyKey: row.key,
        }) as never;

  const registry = {
    record: (input: { externalId: string; idempotencyKey?: string }) => {
      const held = rows.find((row) => row.key === input.idempotencyKey);

      if (held !== undefined) {
        return wrap(held.id);
      }

      const row = {
        id: `r${rows.length + 1}`,
        externalId: input.externalId,
        key: input.idempotencyKey ?? "",
        leased: false,
      };

      rows.push(row);

      return wrap(row.id);
    },
    claimForDispatch: ({ run: id }: { run: string }) => {
      const row = rows.find((candidate) => candidate.id === id);

      const open =
        row !== undefined &&
        row.externalId.startsWith("pending:") &&
        !row.leased;

      if (open) {
        row.leased = true;
      }

      return wrap(run(open ? row : undefined));
    },
    get: (id: string) => wrap(run(rows.find((row) => row.id === id))),
    setEngine: (input: { run: string; externalId: string }) => {
      const row = rows.find((candidate) => candidate.id === input.run);

      if (row !== undefined) {
        row.externalId = input.externalId;
        row.leased = false;
      }

      return wrap(run(row));
    },
  };

  return { registry, rows };
}

describe("startOnce on the run registry", () => {
  it("starts once and records the engine run", async () => {
    const { registry, rows } = fakeRegistry();

    const run = await startOnce(user, approve, ["i1"], { key: "k1", registry });

    expect(run.runId).toBe("wrun_new");
    expect(rows).toHaveLength(1);
    expect(rows[0]?.externalId).toBe("wrun_new");
  });

  it("starts one run for concurrent starts with one key", async () => {
    const { registry, rows } = fakeRegistry();

    const runs = await Promise.all(
      [1, 2, 3].map(() =>
        startOnce(user, approve, ["i1"], { key: "k1", registry }),
      ),
    );

    expect(start).toHaveBeenCalledOnce();
    expect(runs.map((run) => run.runId)).toEqual([
      "wrun_new",
      "wrun_new",
      "wrun_new",
    ]);
    expect(rows).toHaveLength(1);
  });

  it("releases the dispatch claim when the start fails", async () => {
    start.mockRejectedValueOnce(new Error("down"));

    const { registry, rows } = fakeRegistry();

    await expect(
      startOnce(user, approve, ["i1"], { key: "k1", registry }),
    ).rejects.toThrow("down");
    expect(rows[0]?.externalId.startsWith("pending:")).toBe(true);
    expect(rows[0]?.leased).toBe(false);

    const run = await startOnce(user, approve, ["i1"], { key: "k1", registry });

    expect(run.runId).toBe("wrun_new");
    expect(rows).toHaveLength(1);
  });

  it("takes over the run a starter that died before recording it created", async () => {
    const { registry, rows } = fakeRegistry();

    await registry
      .record({
        engine: "workflow-sdk",
        externalId: "pending:dead",
        definition: "approve",
        status: "queued",
        idempotencyKey: "k1",
      })
      .orThrow();
    listRuns.mockResolvedValueOnce({ data: [{ runId: "wrun_dead" }] });

    const run = await startOnce(user, approve, ["i1"], { key: "k1", registry });

    expect(run.runId).toBe("wrun_dead");
    expect(start).not.toHaveBeenCalled();
    expect(rows[0]?.externalId).toBe("wrun_dead");
  });

  it("renews the lease while the engine start runs", async () => {
    const { registry } = fakeRegistry();
    const renewDispatch = vi.fn(() => AsyncResult.from(async () => ok(true)));

    start.mockImplementationOnce(async () => {
      await new Promise((resolve) => {
        setTimeout(resolve, 450);
      });

      return { runId: "wrun_slow" };
    });

    const run = await startOnce(user, approve, ["i1"], {
      key: "k1",
      registry: { ...registry, renewDispatch },
      lease: 1,
    });

    expect(run.runId).toBe("wrun_slow");
    expect(renewDispatch).toHaveBeenCalledWith({ run: "r1", lease: 1 });
  });

  it("refuses a lease under one second", () => {
    const { registry } = fakeRegistry();

    expect(() =>
      startOnce(user, approve, ["i1"], { key: "k1", registry, lease: 0.5 }),
    ).toThrow("a lease of 1 second or more");
  });

  it("throws a typed error without a registry, run keys or start hooks", async () => {
    await expect(
      startOnce(user, approve, ["i1"], { key: "k1" }),
    ).rejects.toMatchObject({ code: "WORKFLOW_RUN_KEYS_MISSING" });
    await expect(
      startOnce(user, approve, ["i1"], { key: "k1" }),
    ).rejects.toBeInstanceOf(WorkflowRunKeysMissingError);
  });
});

const publisher = { publisher: "p1", permissions: ["invoice.approve"] };

const asPublisher = {
  actor: { id: "p1", kind: "user" as const },
  tenant: "t1",
  claims: { bsb_permission_cap: ["invoice.approve"] },
};

describe("workflowStarter", () => {
  it("starts a schedule as its runAs publisher, with the creator as the trigger", async () => {
    const starter = workflowStarter(
      { approve },
      {
        runAs: publisher,
        args: (call, context) => [context, ...(call.input as unknown[])],
      },
    );

    expect(
      await starter({
        source: "schedule",
        workflow: "approve",
        input: ["i1"],
        tenant: "t1",
        actor: "u1",
        idempotencyKey: "schedule:s1:x",
      }),
    ).toBe("wrun_new");
    expect(start.mock.calls[0]?.[1]).toEqual([asPublisher, "i1"]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "schedule:s1:x",
      },
    });
  });

  it("refuses a schedule without runAs, or when runAs returns null", async () => {
    const call = {
      source: "schedule" as const,
      workflow: "approve",
      input: [],
      tenant: "t1",
      actor: "u1",
      idempotencyKey: "schedule:s1:x",
    };

    await expect(workflowStarter({ approve })(call)).rejects.toThrow(
      "needs a runAs publisher",
    );
    await expect(
      workflowStarter({ approve }, { runAs: () => null })(call),
    ).rejects.toThrow("runAs refused");
    await expect(
      workflowStarter(
        { approve },
        { runAs: { publisher: "", permissions: [] } },
      )(call),
    ).rejects.toThrow("needs a publisher");
    expect(start).not.toHaveBeenCalled();
  });

  it("starts an admission request as its actor", async () => {
    const starter = workflowStarter({ approve });
    await starter({
      source: "admission",
      workflow: "approve",
      input: "single",
      tenant: "t1",
      actor: "u1",
      idempotencyKey: "admission:q1",
    });
    expect(start.mock.calls[0]?.[1]).toEqual(["single"]);
    expect(start.mock.calls[0]?.[2]).toMatchObject({
      attributes: { "bsb.actor": "u1", "bsb.key": "admission:q1" },
    });
    await expect(
      starter({
        source: "admission",
        workflow: "missing",
        input: [],
        tenant: undefined,
        actor: undefined,
        idempotencyKey: "k",
      }),
    ).rejects.toThrow('no workflow named "missing"');
  });
});

describe("authorizeHook", () => {
  it("lets the actor resume their own hook", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve(hookMetadata(user)),
    });
    expect((await authorizeHook("t", user)).runId).toBe("wrun_1");
  });

  it("lets a member with the permission resume it, and refuses others", async () => {
    const metadata = hookMetadata(
      { actor: { id: "owner", kind: "user" }, tenant: "t1" },
      "invoice.approve",
    );

    const hook = () => ({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve<unknown>(metadata),
    });

    const can = vi.fn(
      async (tenant: string, permission: string) =>
        tenant === "t1" && permission === "invoice.approve",
    );

    getHookByToken.mockResolvedValueOnce(hook());
    await expect(authorizeHook("t", user, { can })).resolves.toBeDefined();
    expect(can).toHaveBeenCalledWith("t1", "invoice.approve");

    getHookByToken.mockResolvedValueOnce(hook());
    await expect(authorizeHook("t", user)).rejects.toBeInstanceOf(
      HookForbiddenError,
    );
    getHookByToken.mockResolvedValueOnce(hook());
    await expect(authorizeHook("t", {}, { can })).rejects.toThrow(
      "may not resume",
    );
    getHookByToken.mockResolvedValueOnce({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve<unknown>("not an object"),
    });

    const error = await authorizeHook("t", user, { can }).catch(
      (cause: unknown) => cause,
    );

    expect(error).toMatchObject({ status: 403, name: "HookForbiddenError" });
  });
});

describe("startOnEvent", () => {
  it("starts matching events once each, as the runAs publisher", async () => {
    const handler = startOnEvent(approve, {
      types: ["invoice.*"],
      runAs: publisher,
    });

    await handler([
      event(),
      event({ id: "e2", type: "customer.created" }),
      event({ id: "e3", actorId: null, tenant: null, type: "invoice.voided" }),
    ]);
    expect(start).toHaveBeenCalledTimes(2);
    expect(start.mock.calls[0]?.[1]).toEqual([{ invoice: "i1" }]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "event:e1",
      },
    });
    expect(start.mock.calls[1]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "event:e3",
      },
    });
  });

  it("maps arguments, matches every type with * and skips a refused event", async () => {
    const handler = startOnEvent(approve, {
      types: ["*"],
      args: (entry): [string] => [entry.id],
      runAs: (entry) => (entry.id === "e1" ? publisher : null),
      world: world as never,
    });

    await handler([event({ type: "anything" }), event({ id: "e2" })]);
    expect(start).toHaveBeenCalledOnce();
    expect(start.mock.calls[0]?.[1]).toEqual(["e1"]);

    const exact = startOnEvent(approve, {
      types: ["invoice.paid"],
      runAs: publisher,
    });

    await exact([event({ type: "invoice.paidx" })]);
    expect(start).toHaveBeenCalledOnce();
  });

  it("records a ticket per event and passes the publisher's context to args", async () => {
    const seen: unknown[] = [];

    const handler = startOnEvent(approve, {
      types: ["*"],
      runAs: publisher,
      ticket: (entry) => (entry.id === "e1" ? `ticket:${entry.id}` : undefined),
      args: (entry, context): [string] => {
        seen.push(context);

        return [entry.id];
      },
    });

    await handler([event(), event({ id: "e2" })]);
    expect(seen).toEqual([
      { ...asPublisher, ticket: "ticket:e1" },
      asPublisher,
    ]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.ticket": "ticket:e1",
        "bsb.key": "event:e1",
      },
    });
  });
});

describe("protectWebHandler", () => {
  it("answers 401 without a session and 403 without the permission", async () => {
    const handler = vi.fn(async () => new Response("ok"));
    const answers: (boolean | undefined)[] = [undefined, false, true];

    const protectedHandler = protectWebHandler(handler, "workflows.read", {
      can: (_request, permission) => {
        expect(permission).toBe("workflows.read");

        return answers.shift();
      },
    });

    const request = new Request("https://app.test/_workflow");
    const unauthorized = await protectedHandler(request);
    expect(unauthorized.status).toBe(401);
    expect(unauthorized.headers.get("content-type")).toBe(
      "application/problem+json",
    );
    expect(await unauthorized.json()).toMatchObject({ title: "Unauthorized" });
    expect((await protectedHandler(request)).status).toBe(403);
    expect(await (await protectedHandler(request)).text()).toBe("ok");
    expect(handler).toHaveBeenCalledOnce();
  });
});

describe("startFor retention, deployment and hook", () => {
  const flow = async (): Promise<void> => undefined;

  it("forwards retention, deploymentId and the hook to start", async () => {
    await startFor(user, flow, [], {
      retention: 0,
      deploymentId: "latest",
      hook: { token: "tok", minRetentionMs: 5000, metadata: { a: 1 } },
    });
    expect(start.mock.calls.at(-1)?.[2]).toMatchObject({
      experimental_retention: 0,
      deploymentId: "latest",
      experimental_hook: {
        token: "tok",
        experimental_minRetention: 5000,
        metadata: { a: 1 },
      },
    });
  });

  it("returns the owner's run when the hook token is taken", async () => {
    start.mockRejectedValueOnce(
      Object.assign(new Error("taken"), {
        name: "HookConflictError",
        kind: "start",
        conflictingRunId: "wrun_owner",
      }),
    );
    const run = await startFor(user, flow, [], { hook: { token: "tok" } });
    expect(run.runId).toBe("wrun_owner");
  });

  it("rethrows other start errors and rejects an empty token", async () => {
    start.mockRejectedValueOnce(new Error("boom"));
    await expect(startFor(user, flow, [])).rejects.toThrow("boom");
    await expect(
      startFor(user, flow, [], { hook: { token: "" } }),
    ).rejects.toThrow("needs a token");
  });
});

describe("startFor with a mirror", () => {
  it("records the started run with its tenant, actor and subject", async () => {
    const recorded: Record<string, unknown>[] = [];

    await startFor(user, approve, ["i1"], {
      subject: { type: "invoice", id: "inv_1" },
      attributes: { source: "test" },
      mirror: {
        record: (input) => {
          recorded.push({ ...input });

          return AsyncResult.from(async () => ok("run_1"));
        },
      },
    });

    expect(recorded).toEqual([
      {
        engine: "workflow-sdk",
        externalId: "wrun_new",
        definition: "approve",
        status: "queued",
        tenant: "t1",
        actor: "u1",
        subject: { type: "invoice", id: "inv_1" },
        mode: "live",
        attributes: { source: "test" },
      },
    ]);
  });

  it("still resolves the run when the mirror write fails", async () => {
    const error = vi.spyOn(console, "error").mockReturnValue(undefined);

    const run = await startFor(user, approve, ["i1"], {
      mirror: {
        record: () =>
          AsyncResult.from(async () => {
            throw new Error("down");
          }),
      },
    });

    expect(run.runId).toBe("wrun_new");
    error.mockRestore();
  });
});
