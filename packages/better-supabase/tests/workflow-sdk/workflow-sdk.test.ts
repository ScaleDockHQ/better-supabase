import { beforeEach, describe, expect, it, vi } from "vitest";
import { HookConflictError, WorkflowStartError } from "workflow/errors";

import type { StartOnceRegistry } from "../../src/workflow-sdk/index.ts";

import { AsyncResult, ok } from "../../src/core/result.ts";

const start = vi.fn(
  async (_workflow: unknown, _args: unknown[], _options: unknown) => ({
    runId: "wrun_new",
  }),
);

const getRun = vi.fn((runId: string) => ({ runId }));

const listRuns = vi.fn(
  async (_params: unknown): Promise<{ data: { runId: string }[] }> => ({
    data: [],
  }),
);

const world = { analytics: { runs: { list: listRuns } } };

vi.mock("workflow/api", () => ({ start, getRun }));

vi.mock("workflow/runtime", () => ({ getWorld: async () => world }));

vi.mock("workflow", () => ({ createHook: vi.fn(), sleep: vi.fn() }));

const {
  contextAttributes,
  startChild,
  startFor,
  startOnce,
  WorkflowRunKeysMissingError,
  workflowContext,
} = await import("../../src/workflow-sdk/workflow-sdk.ts");

const user = { actor: { id: "u1", kind: "user" as const }, tenant: "t1" };
const approve = async (_id: string): Promise<void> => undefined;

beforeEach(() => {
  start.mockClear();
  listRuns.mockClear();
  listRuns.mockResolvedValue({ data: [] });
});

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
    expect(runKeys.claim).toHaveBeenCalledWith("k1", "t1");
    expect(runKeys.set).toHaveBeenCalledWith("k1", "wrun_new", "t1");
    expect(start).toHaveBeenCalledOnce();
  });

  it("keeps one tenant's key apart from another tenant's", async () => {
    const held = new Map<string, string | undefined>();

    const slot = (key: string, tenant?: string): string =>
      JSON.stringify([tenant ?? null, key]);

    const runKeys = {
      claim: vi.fn(async (key: string, tenant?: string) => {
        if (held.has(slot(key, tenant))) {
          return { claimed: false, runId: held.get(slot(key, tenant)) };
        }

        held.set(slot(key, tenant), undefined);

        return { claimed: true, runId: undefined };
      }),
      set: vi.fn(async (key: string, runId: string, tenant?: string) => {
        held.set(slot(key, tenant), runId);
      }),
      release: vi.fn(async (key: string, tenant?: string) => {
        held.delete(slot(key, tenant));
      }),
    };

    const keyed = { ...world, runKeys } as never;
    const other = { actor: { id: "u2", kind: "user" as const }, tenant: "t2" };

    start.mockResolvedValueOnce({ runId: "wrun_t1" });
    start.mockResolvedValueOnce({ runId: "wrun_t2" });

    const first = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    const second = await startOnce(other, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    const again = await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    const untenanted = await startOnce({}, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    expect(first.runId).toBe("wrun_t1");
    expect(second.runId).toBe("wrun_t2");
    expect(again.runId).toBe("wrun_t1");
    expect(untenanted.runId).toBe("wrun_new");
    expect(start).toHaveBeenCalledTimes(3);
    expect(runKeys.claim.mock.calls).toEqual([
      ["k1", "t1"],
      ["k1", "t2"],
      ["k1", "t1"],
      ["k1", undefined],
    ]);
    expect(listRuns.mock.calls.map(([params]) => params)).toEqual([
      expect.objectContaining({
        attributes: { "bsb.key": "k1", "bsb.tenant": "t1" },
      }),
      expect.objectContaining({
        attributes: { "bsb.key": "k1", "bsb.tenant": "t2" },
      }),
      expect.objectContaining({ attributes: { "bsb.key": "k1" } }),
    ]);
  });

  it("looks only at the tenant's runs once the wait for a key runs out", async () => {
    vi.useFakeTimers();

    const { world: keyed } = keyedWorld([]);

    const pending = startOnce(user, approve, ["i1"], {
      key: "k1",
      world: keyed,
    });

    const failure = pending.catch((error: unknown) => error);

    await vi.advanceTimersByTimeAsync(6000);

    expect(await failure).toBeInstanceOf(Error);
    expect(await failure).toMatchObject({
      message: expect.stringContaining("has not finished"),
    });

    expect(listRuns).toHaveBeenCalledWith(
      expect.objectContaining({
        attributes: { "bsb.key": "k1", "bsb.tenant": "t1" },
      }),
    );

    vi.useRealTimers();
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
    expect(runKeys.set).toHaveBeenCalledWith("k1", "wrun_legacy", "t1");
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
    expect(runKeys.release).toHaveBeenCalledWith("k1", "t1");
    expect(runKeys.set).not.toHaveBeenCalled();
  });

  it("refuses an empty or long key", async () => {
    await expect(
      startOnce(user, approve, ["i1"], { key: "" }),
    ).rejects.toBeInstanceOf(TypeError);
    await expect(
      startOnce(user, approve, ["i1"], { key: "k".repeat(501) }),
    ).rejects.toBeInstanceOf(TypeError);
  });

  it("rejects a bad option instead of throwing when called", async () => {
    const calls = [
      () => startOnce(user, approve, ["i1"], { key: "" }),
      () => startOnce(user, approve, ["i1"], { key: "k1", lease: 0 }),
      () =>
        startOnce(user, approve, ["i1"], { key: "k1", keyRetentionMs: 0.5 }),
    ];

    for (const call of calls) {
      let pending: Promise<unknown> | undefined;

      expect(() => {
        pending = call();
      }).not.toThrow();

      await expect(pending).rejects.toBeInstanceOf(TypeError);
    }

    expect(start).not.toHaveBeenCalled();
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
      hook: { token: 'bsb:once:["t1","k1"]', minRetention: 3_600_000 },
    });

    await startOnce({ ...user, tenant: "t2" }, approve, ["i1"], {
      key: "k1",
      world: hookWorld(),
      keyRetentionMs: 5000,
    });

    expect(start.mock.lastCall?.[2]).toMatchObject({
      hook: { token: 'bsb:once:["t2","k1"]', minRetention: 5000 },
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

    expect(start.mock.lastCall?.[2]).toMatchObject({ hook: { token: "own" } });

    await startOnce(user, approve, ["i1"], {
      key: "k1",
      world: hookWorld(false),
    });

    expect(start.mock.lastCall?.[2]).toMatchObject({
      hook: { token: 'bsb:once:["t1","k1"]' },
    });
    expect(start.mock.lastCall?.[2]).not.toHaveProperty("hook.minRetention");
  });

  it("refuses a retention that is not a positive whole number", async () => {
    for (const keyRetentionMs of [0, -1, 1.5]) {
      await expect(
        startOnce(user, approve, ["i1"], { key: "k1", keyRetentionMs }),
      ).rejects.toThrow("a keyRetentionMs of 1 or more");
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

  it("refuses a lease under one second", async () => {
    const { registry } = fakeRegistry();

    await expect(
      startOnce(user, approve, ["i1"], { key: "k1", registry, lease: 0.5 }),
    ).rejects.toThrow("a lease of 1 second or more");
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
      hook: { token: "tok", minRetention: 5000, metadata: { a: 1 } },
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

  it("reads a refused start with the SDK's own check", async () => {
    start.mockRejectedValueOnce(
      new HookConflictError("tok", "wrun_owner", { kind: "start" }),
    );

    const run = await startFor(user, flow, [], { hook: { token: "tok" } });

    expect(run.runId).toBe("wrun_owner");

    // A hook conflict inside a run is not a refused start.
    const inRun = new HookConflictError("tok", "wrun_other");

    start.mockRejectedValueOnce(inRun);

    await expect(
      startFor(user, flow, [], { hook: { token: "tok" } }),
    ).rejects.toBe(inRun);

    const lookalike = {
      name: "HookConflictError",
      kind: "start",
      conflictingRunId: "wrun_fake",
    };

    start.mockRejectedValueOnce(lookalike);

    await expect(
      startFor(user, flow, [], { hook: { token: "tok" } }),
    ).rejects.toBe(lookalike);
  });

  it("retries a start it could not confirm with the same token", async () => {
    start.mockRejectedValueOnce(new WorkflowStartError("wrun_cand", "queue"));

    const run = await startFor(user, flow, [], { hook: { token: "tok" } });

    expect(run.runId).toBe("wrun_new");
    expect(start).toHaveBeenCalledTimes(2);
    expect(
      start.mock.calls.map(
        ([, , options]) => (options as { hook: { token: string } }).hook.token,
      ),
    ).toEqual(["tok", "tok"]);
  });

  it("resolves to the first candidate when the retry finds it admitted", async () => {
    start
      .mockRejectedValueOnce(new WorkflowStartError("wrun_cand", "admission"))
      .mockRejectedValueOnce(
        new HookConflictError("tok", "wrun_cand", { kind: "start" }),
      );

    const run = await startFor(user, flow, [], { hook: { token: "tok" } });

    expect(run.runId).toBe("wrun_cand");
    expect(start).toHaveBeenCalledTimes(2);
  });

  it("gives up on a start that stays unconfirmed after three tries", async () => {
    const unknown = new WorkflowStartError("wrun_cand", "admission");

    start
      .mockRejectedValueOnce(unknown)
      .mockRejectedValueOnce(unknown)
      .mockRejectedValueOnce(unknown);

    await expect(
      startFor(user, flow, [], { hook: { token: "tok" } }),
    ).rejects.toBe(unknown);
    expect(start).toHaveBeenCalledTimes(3);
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
