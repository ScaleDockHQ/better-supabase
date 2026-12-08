import { Pool } from "pg";
import { afterAll, beforeEach, describe, expect, it, vi } from "vitest";

import type { SqlClient } from "../../src/postgres/executor.ts";

import { createWorkflows } from "../../src/blocks/workflows/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { dbUrl, reachable } from "./block-session.ts";

// The engine is stubbed: each start takes as long as the test says and counts
// how many runs it created. The run registry is the real one on the stack.
const gates: (() => void)[] = [];
let started = 0;

const start = vi.fn(async () => {
  started += 1;
  const runId = `wrun_once_${String(started)}_${crypto.randomUUID()}`;
  await new Promise<void>((resolve) => {
    gates.push(resolve);
  });

  return { runId };
});

const getRun = vi.fn((runId: string) => ({ runId }));

vi.mock(
  import("workflow/api"),
  () => ({ start, getRun, getHookByToken: vi.fn() }) as never,
);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => ({}) }) as never,
);

vi.mock(import("workflow"), () => ({ createHook: vi.fn(), sleep: vi.fn() }));

const { startOnce } = await import("../../src/workflow-sdk/index.ts");

const live = await reachable();
const ACME = "00000000-0000-4000-8000-000000000001";
const PREFIX = `start-once:${crypto.randomUUID()}`;
const once = async (_id: string): Promise<void> => undefined;

/** Lets every start that is waiting finish, now and until `stop` is called. */
function openGates(): () => void {
  const timer = setInterval(() => {
    for (const release of gates.splice(0)) {
      release();
    }
  }, 20);

  return () => {
    clearInterval(timer);
  };
}

/** Resolves once `count` starts are waiting on their gate. */
async function waitForStarts(count: number): Promise<void> {
  for (let attempt = 0; attempt < 200 && gates.length < count; attempt += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, 10);
    });
  }
}

describe.skipIf(!live)("startOnce on the run registry", () => {
  // One connection per call, so concurrent starts run in separate sessions.
  const pool = new Pool({ connectionString: dbUrl, max: 12 });

  const client: SqlClient = {
    queryRaw: async <T>(text: string, params?: unknown[]): Promise<T[]> =>
      (await pool.query(text, params)).rows as T[],
  };

  const registry = createWorkflows({ transport: sqlTransport(client) }).runs;

  beforeEach(() => {
    started = 0;
    gates.length = 0;
    start.mockClear();
  });

  afterAll(async () => {
    await pool.query(
      "delete from better_supabase.workflow_runs where idempotency_key like $1",
      [`${PREFIX}%`],
    );
    await pool.end();
  });

  it("starts one run for eight concurrent starts of one key", async () => {
    const key = `${PREFIX}:burst`;
    const stop = openGates();

    try {
      const runs = await Promise.all(
        Array.from({ length: 8 }, () =>
          startOnce({ tenant: ACME }, once, ["a"], { key, registry }),
        ),
      );

      expect(start).toHaveBeenCalledOnce();
      expect(new Set(runs.map((run) => run.runId)).size).toBe(1);
    } finally {
      stop();
    }
  });

  it("starts no second run when the engine start outlives the lease", async () => {
    const key = `${PREFIX}:lease`;
    const options = { key, registry, lease: 1 };
    const first = startOnce({ tenant: ACME }, once, ["a"], options);
    await waitForStarts(1);

    // The first start waits on the engine for 2.5 s, past its 1 s lease, and
    // a second start comes in after 1.5 s.
    await new Promise((resolve) => {
      setTimeout(resolve, 1500);
    });
    const second = startOnce({ tenant: ACME }, once, ["a"], options);
    await new Promise((resolve) => {
      setTimeout(resolve, 1000);
    });
    const stop = openGates();

    try {
      const [a, b] = await Promise.all([first, second]);

      expect(start).toHaveBeenCalledOnce();
      expect(b.runId).toBe(a.runId);
    } finally {
      stop();
    }
  });

  it("lets the next start take over a key whose starter died before it started", async () => {
    const key = `${PREFIX}:dead`;

    // A starter that reserved the key and died holds a lease that ran out.
    await registry
      .record({
        engine: "workflow-sdk",
        externalId: `pending:${crypto.randomUUID()}`,
        definition: "once",
        status: "queued",
        tenant: ACME,
        idempotencyKey: key,
      })
      .orThrow();
    await pool.query(
      "update better_supabase.workflow_runs set dispatch_expires_at = now() - interval '1 second' where idempotency_key = $1",
      [key],
    );
    const stop = openGates();

    try {
      const run = await startOnce({ tenant: ACME }, once, ["a"], {
        key,
        registry,
      });

      expect(start).toHaveBeenCalledOnce();

      const { rows } = await pool.query<{ external_id: string }>(
        "select external_id from better_supabase.workflow_runs where idempotency_key = $1",
        [key],
      );

      expect(rows).toEqual([{ external_id: run.runId }]);
    } finally {
      stop();
    }
  });
});
