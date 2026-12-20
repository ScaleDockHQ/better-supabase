import type { PoolClient } from "pg";

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";
import { FIXTURE_TENANT_SQL } from "./fixture-tenant.ts";
import { backendPid, pauseOwner, waitUntilBlocked } from "./interleave.ts";

const live = await reachable();

/**
 * Claims across real connections. The harness in
 * `tasks-coordination.integration.test.ts` runs one rolled-back transaction, so
 * it can't show two workers racing. This file commits its own organization and
 * tasks (it renders the tasks block), runs each worker in a transaction of its
 * own as the service role, and deletes everything it made. Workers are told
 * apart by profile name, because a holder that claims again keeps its token
 * (ADR 1112) and the service role has no user id.
 */
describe.skipIf(!live)("concurrent task claims", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 12 });
  const orgs: string[] = [];

  // Other files commit renders of the pipelines module with their own
  // subjects, so this file commits the tasks render it claims against. It
  // leaves out the organizations module.
  beforeAll(async () => {
    const layout: BlockSqlLayout = {
      subjects: withBlockSubjects({}, ["tasks"], {
        tasks: { tables: { projects: "work_projects" } },
      }),
      modules: {
        tasks: {
          tables: { projects: "work_projects" },
          options: {
            needs: { kind: "blocks" },
            claims: { lease: 60, maxLease: 600 },
          },
        },
      },
    };

    const session = await BlockSession.open(pool);

    try {
      await session.install(
        ["subjects", "rank", "relations", "pipelines", "messaging", "tasks"],
        layout,
      );

      // The render replaces the fixture's tenant helper, which the stack's
      // row level security policies call.
      await session.client.query(FIXTURE_TENANT_SQL);
      await session.client.query("commit");
    } finally {
      session.client.release();
    }
  });

  afterAll(async () => {
    try {
      for (const org of orgs) {
        await pool.query(
          "delete from better_supabase.task_claims where tenant_id = $1",
          [org],
        );

        await pool.query(
          "delete from better_supabase.tasks where tenant_id = $1",
          [org],
        );

        await pool.query("delete from public.organizations where id = $1", [
          org,
        ]);
      }
    } finally {
      await pool.end();
    }
  });

  const asService = (client: PoolClient): Promise<unknown> =>
    client.query("select set_config('request.jwt.claims', $1, true)", [
      JSON.stringify({ role: "service_role" }),
    ]);

  /** An organization with `count` ready work items, committed. */
  const setup = async (
    count: number,
  ): Promise<{ org: string; tasks: string[] }> => {
    const org = crypto.randomUUID();

    await pool.query(
      "insert into public.organizations (id, name, slug) values ($1, 'Claims race', $2)",
      [org, `claims-${org.slice(0, 8)}`],
    );

    orgs.push(org);
    const client = await pool.connect();

    try {
      await client.query("begin");
      await asService(client);
      const team = crypto.randomUUID();
      const tasks: string[] = [];

      for (let index = 0; index < count; index += 1) {
        const {
          rows: [row],
        } = await client.query<{ task: { id: string } }>(
          "select better_supabase.create_task($1, $2, null) as task",
          [org, { title: `Task ${String(index)}`, teamId: team }],
        );

        tasks.push(row!.task.id);
      }

      await client.query("commit");

      return { org, tasks };
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }
  };

  const worker = (index: number) =>
    JSON.stringify({ kind: "agent", name: `worker-${String(index)}` });

  const claimNext = async (
    org: string,
    index: number,
  ): Promise<string | undefined> => {
    const client = await pool.connect();

    try {
      await client.query("begin");
      await asService(client);

      try {
        const {
          rows: [row],
        } = await client.query<{ claimed: { task: { id: string } } }>(
          "select better_supabase.claim_next_task($1, null, null, $2::jsonb) as claimed",
          [org, worker(index)],
        );

        await client.query("commit");

        return row?.claimed.task.id;
      } catch (error) {
        await client.query("rollback");

        if ((error as { hint?: string }).hint === "TASK_NOTHING_READY") {
          return undefined;
        }

        throw error;
      }
    } finally {
      client.release();
    }
  };

  it("hands each ready task to exactly one of many racing workers", async () => {
    const { org, tasks } = await setup(5);

    const results = await Promise.all(
      Array.from({ length: 8 }, (_, index) => claimNext(org, index)),
    );

    const won = results.filter((id): id is string => id !== undefined);

    expect(won).toHaveLength(5);
    expect(new Set(won).size).toBe(5);
    expect(new Set(won)).toEqual(new Set(tasks));

    const { rows } = await pool.query(
      "select 1 from better_supabase.task_claims where tenant_id = $1",
      [org],
    );

    expect(rows).toHaveLength(5);
  });

  it("skips a task another open transaction is claiming instead of waiting", async () => {
    const { org, tasks } = await setup(1);
    const holder = await pool.connect();

    try {
      await holder.query("begin");
      await asService(holder);

      const {
        rows: [row],
      } = await holder.query<{ claimed: { task: { id: string } } }>(
        "select better_supabase.claim_next_task($1, null, null, $2::jsonb) as claimed",
        [org, worker(0)],
      );

      expect(row?.claimed.task.id).toBe(tasks[0]);

      // The first claim is not committed and holds the row lock. The second
      // worker must return at once with nothing, not block on the lock.
      const outcome = await Promise.race([
        claimNext(org, 1).then((id) => ({ id })),
        new Promise<"blocked">((resolve) => {
          setTimeout(() => {
            resolve("blocked");
          }, 5000);
        }),
      ]);

      expect(outcome).toEqual({ id: undefined });

      await holder.query("commit");
    } catch (error) {
      await holder.query("rollback");
      throw error;
    } finally {
      holder.release();
    }
  });

  it("picks the next task when its pick read a claim that commits right after", async () => {
    // Before 344f900d3b a worker whose pick took its snapshot while another
    // worker's claim was still open could lock the same task once that claim
    // committed, then fail in claim_task with TASK_CLAIMED. The pause stops
    // the second pick after its snapshot, on the live claim of a task held
    // before the race, until the first claim commits.
    const { org, tasks } = await setup(3);
    const [held, raced, spare] = tasks;

    expect(await claimNext(org, 9)).toBe(held);

    const pause = await pauseOwner(pool, {
      schema: "public",
      fn: "better_supabase.claim_next_task(uuid, jsonb, integer, jsonb)",
      paused: "better_supabase.task_claims",
      readable: ["better_supabase.task_assignees"],
      owned: ["better_supabase.tasks"],
      // The service role reaches the auth helpers and the block's
      // functions; its bypassrls is an attribute, which members don't get.
      grants: ["grant service_role"],
    });

    const first = await pool.connect();
    const second = await pool.connect();

    try {
      await first.query("begin");
      await asService(first);

      const {
        rows: [row],
      } = await first.query<{ claimed: { task: { id: string } } }>(
        "select better_supabase.claim_next_task($1, null, null, $2::jsonb) as claimed",
        [org, worker(0)],
      );

      expect(row?.claimed.task.id).toBe(raced);

      await second.query("begin");
      await asService(second);
      const pid = await backendPid(second);

      await pause.hold();

      const late = second
        .query<{ claimed: { task: { id: string } } }>(
          "select better_supabase.claim_next_task($1, null, null, $2::jsonb) as claimed",
          [org, worker(1)],
        )
        .then(
          (result) => result.rows[0]?.claimed.task.id,
          (error: unknown) => (error as { hint?: string }).hint ?? "error",
        );

      await waitUntilBlocked(pool, pid, late);
      await first.query("commit");
      await pause.release();

      expect(await late).toBe(spare);

      await second.query("commit");
    } finally {
      await pause.release();
      await first.query("rollback");
      await second.query("rollback");
      first.release();
      second.release();
      await pause.drop();
    }
  });

  it("lets exactly one of two concurrent claims on the same task win", async () => {
    const { org, tasks } = await setup(1);

    const attempt = async (index: number): Promise<string> => {
      const client = await pool.connect();

      try {
        await client.query("begin");
        await asService(client);

        try {
          await client.query(
            "select better_supabase.claim_task($1, null, $2::jsonb)",
            [tasks[0], worker(index)],
          );

          await client.query("commit");

          return "won";
        } catch (error) {
          await client.query("rollback");

          return (error as { hint?: string }).hint ?? "error";
        }
      } finally {
        client.release();
      }
    };

    const results = await Promise.all([attempt(0), attempt(1)]);

    expect(results.toSorted()).toEqual(["TASK_CLAIMED", "won"]);

    const { rows } = await pool.query(
      "select 1 from better_supabase.task_claims where tenant_id = $1",
      [org],
    );

    expect(rows).toHaveLength(1);
  });
});
