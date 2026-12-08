import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { moduleBody } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const pool = new Pool({ connectionString: dbUrl });

const TABLE_BACKEND = {
  rerunnable: true,
  modules: { queue: { options: { backend: "table", scheduler: "drain" } } },
} as const;

describe.skipIf(!live)("queue 17 to 18 on the table backend", () => {
  afterAll(() => pool.end());

  it("rebuilds the ready index with id and sets the autovacuum options", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(moduleBody("queue", TABLE_BACKEND)!);
      // The table as queue 17 left it.
      await s.client.query(`
        drop index better_supabase.job_messages_ready_idx;
        create index job_messages_ready_idx on better_supabase.job_messages (queue, visible_at) where archived_at is null;
        alter table better_supabase.job_messages reset (autovacuum_vacuum_scale_factor, autovacuum_vacuum_threshold, autovacuum_analyze_scale_factor, autovacuum_analyze_threshold);
      `);

      const [plan] = upgradePlan(
        [{ module: "queue", version: 17 }],
        TABLE_BACKEND,
      );

      for (const step of plan!.steps) {
        await s.client.query(step.sql);
      }

      await s.client.query(moduleBody("queue", TABLE_BACKEND)!);

      expect(
        await s.rows<{ index: string; options: string[] }>(
          `select pg_get_indexdef('better_supabase.job_messages_ready_idx'::regclass) as index,
             (select reloptions from pg_class where oid = 'better_supabase.job_messages'::regclass) as options`,
        ),
      ).toEqual([
        {
          index:
            "CREATE INDEX job_messages_ready_idx ON better_supabase.job_messages USING btree (queue, visible_at, id) WHERE (archived_at IS NULL)",
          options: [
            "autovacuum_vacuum_scale_factor=0",
            "autovacuum_vacuum_threshold=1000",
            "autovacuum_analyze_scale_factor=0",
            "autovacuum_analyze_threshold=1000",
          ],
        },
      ]);
    } finally {
      await s.close();
    }
  });
});
