import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { upgradePlan } from "../../src/sql/upgrade.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const VERSION_3 = `
alter table better_supabase.support_sessions drop constraint bsb_support_sessions_ended_by_check;
alter table better_supabase.support_sessions add constraint bsb_support_sessions_ended_by_check
  check (ended_by in ('admin', 'expired', 'revoked'));
alter table better_supabase.support_sessions drop column grant_ref;
alter table better_supabase.support_sessions drop column tenant_scoped;
alter table better_supabase.support_sessions drop column kind;
`;

describe.skipIf(!live)("impersonation upgrade from version 3", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("replaces the ended_by check, so grant_revoked is accepted and one check remains", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(VERSION_3);

      const [plan] = upgradePlan([{ module: "impersonation", version: 3 }], {
        modules: {},
      });

      for (const step of plan!.steps) {
        await s.client.query(step.sql);
      }

      expect(
        await s.rows<{ name: string }>(
          `select conname as name from pg_constraint
           where conrelid = 'better_supabase.support_sessions'::regclass
             and contype = 'c' and pg_get_constraintdef(oid) like '%ended_by%'`,
        ),
      ).toEqual([{ name: "bsb_support_sessions_ended_by_check" }]);

      await s.service();

      expect(
        await s.rows<{ ended_by: string }>(
          `insert into better_supabase.support_sessions (reason, expires_at, ended_at, ended_by)
           values ('upgrade check', now() + interval '1 hour', now(), 'grant_revoked')
           returning ended_by`,
        ),
      ).toEqual([{ ended_by: "grant_revoked" }]);
    } finally {
      await s.close();
    }
  });
});
