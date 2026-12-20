import type { PoolClient } from "pg";

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { dbUrl, reachable } from "./block-session.ts";
import { fixtureFunctionsSql } from "./fixture-tenant.ts";

const live = await reachable();

const ACME = "00000000-0000-4000-8000-000000000001";
const GLOBEX = "00000000-0000-4000-8000-000000000002";
const SERVICE = `set role service_role; select set_config('request.jwt.claims', '{"role":"service_role"}', false)`;

/** One connection acting as the service role, as a worker would. */
async function worker(pool: Pool): Promise<PoolClient> {
  const client = await pool.connect();

  await client.query(SERVICE);

  return client;
}

async function value<T>(
  client: PoolClient,
  sql: string,
  params: readonly unknown[] = [],
): Promise<T> {
  const { rows } = await client.query<{ value: T }>(sql, [...params]);

  return rows[0]!.value;
}

async function errorOf(
  promise: Promise<unknown>,
): Promise<{ code?: string; hint?: string }> {
  try {
    await promise;
  } catch (error) {
    return error as { code?: string; hint?: string };
  }

  throw new Error("Expected the statement to fail");
}

// Two sessions on the example stack: process_import_dry_run locks the run and
// its chunks for the whole call, and the default count location is one upsert.
describe.skipIf(!live)("imports under concurrent sessions", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 4 });
  const sources: string[] = [];

  async function dryRun(client: PoolClient): Promise<string> {
    const source = `dry-concurrent-${crypto.randomUUID()}`;

    sources.push(source);

    const run = await value<string>(
      client,
      `select better_supabase.start_import_run($1, $2, '{"dryRun":true,"plan":{"waves":[["customer"],["customer_note"]]}}'::jsonb) ->> 'id' as value`,
      [ACME, source],
    );

    await client.query("select better_supabase.mark_import_running($1)", [run]);
    await client.query(
      `select better_supabase.store_import_chunk($1, 'customer_note', 0, '[{"key":"n1","data":{"body":"concurrent"},"refs":{"customer":"c1"}}]'::jsonb)`,
      [run],
    );
    await client.query(
      `select better_supabase.store_import_chunk($1, 'customer', 0, '[{"key":"c1","data":{"name":"Concurrent","kvk":"77"}}]'::jsonb)`,
      [run],
    );

    return run;
  }

  // The runs import the fixture's customer and customer_note entities, and the
  // count needs its default location; a default render committed by an
  // earlier file has neither.
  beforeAll(async () => {
    const client = await pool.connect();

    try {
      await client.query("begin");
      await client.query(
        fixtureFunctionsSql([
          "900_better_supabase_064_imports.sql",
          "900_better_supabase_081_inventory.sql",
        ]),
      );
      await client.query("commit");
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }
  });

  afterAll(async () => {
    await pool.query(
      "delete from better_supabase.import_runs where source = any($1::text[])",
      [sources],
    );
    await pool.end();
  });

  it("runs one dry run at a time, keeps a worker out and counts each chunk once", async () => {
    const first = await worker(pool);
    const second = await worker(pool);

    try {
      const run = await dryRun(first);

      await first.query("begin");

      const outcome = await value<{ processed: number; failed: number }>(
        first,
        "select better_supabase.process_import_dry_run($1) as value",
        [run],
      );

      expect(outcome).toMatchObject({ processed: 2, failed: 0 });

      await second.query("set lock_timeout = '300ms'");

      expect(
        await errorOf(
          second.query("select better_supabase.process_import_dry_run($1)", [
            run,
          ]),
        ),
      ).toMatchObject({ code: "55P03" });
      expect(
        await value(
          second,
          "select better_supabase.process_import_chunk($1, 'customer', 0) as value",
          [run],
        ),
      ).toEqual({ skipped: true });

      await first.query("commit");

      const again = await value<{
        processed: number;
        counts: Record<string, { inserted: number }>;
      }>(second, "select better_supabase.process_import_dry_run($1) as value", [
        run,
      ]);

      expect(again.processed).toBe(0);
      expect(again.counts["customer"]?.inserted).toBe(1);
      expect(again.counts["customer_note"]?.inserted).toBe(1);
      expect(
        await value<number>(
          second,
          "select count(*)::int as value from better_supabase.import_dry_run_keys where run_id = $1",
          [run],
        ),
      ).toBe(2);
    } finally {
      await first.query("rollback").catch(() => undefined);
      first.release();
      second.release();
    }
  });

  it("refuses a dry run while a worker holds one of its chunks", async () => {
    const client = await worker(pool);

    try {
      const run = await dryRun(client);

      await client.query(
        "select better_supabase.claim_import_chunk($1, 'customer', 0)",
        [run],
      );

      expect(
        await errorOf(
          client.query("select better_supabase.process_import_dry_run($1)", [
            run,
          ]),
        ),
      ).toMatchObject({ code: "PT409", hint: "IMPORT_DRY_RUN_BUSY" });
    } finally {
      client.release();
    }
  });

  it("makes one default count location when two batches need it at once", async () => {
    const admin = await pool.connect();
    const first = await worker(pool);
    const second = await worker(pool);

    const { rows: active } = await admin.query<{ id: string }>(
      "select id from better_supabase.inventory_locations where tenant_id = $1 and active",
      [GLOBEX],
    );

    const count = (client: PoolClient) =>
      value<string>(
        client,
        `select better_supabase.import_stock_count(gen_random_uuid(), jsonb_build_object('tenant', $1::text, 'data', '{"lines":[]}'::jsonb), null) ->> 'subjectId' as value`,
        [GLOBEX],
      );

    try {
      await admin.query(
        "update better_supabase.inventory_locations set active = false where tenant_id = $1",
        [GLOBEX],
      );
      await admin.query(
        "delete from better_supabase.inventory_locations where tenant_id = $1 and code = 'MAIN'",
        [GLOBEX],
      );

      await first.query("begin");
      await second.query("begin");
      const one = await count(first);
      // The second batch waits on the first one's new (tenant, code) row.
      const waiting = count(second);

      await first.query("commit");
      const two = await waiting;

      await second.query("commit");

      const { rows } = await admin.query<{ location: string }>(
        "select location_id::text as location from better_supabase.stock_counts where id = any($1::uuid[])",
        [[one, two]],
      );

      expect(rows).toHaveLength(2);
      expect(new Set(rows.map((row) => row.location)).size).toBe(1);

      await admin.query(
        "delete from better_supabase.stock_counts where id = any($1::uuid[])",
        [[one, two]],
      );
    } finally {
      await first.query("rollback").catch(() => undefined);
      await second.query("rollback").catch(() => undefined);
      await admin.query(
        "delete from better_supabase.inventory_locations where tenant_id = $1 and code = 'MAIN'",
        [GLOBEX],
      );
      await admin.query(
        "update better_supabase.inventory_locations set active = true where id = any($1::uuid[])",
        [active.map((row) => row.id)],
      );
      admin.release();
      first.release();
      second.release();
    }
  });
});
