import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const BLOCKS = ["rate-limit", "idempotency", "webhook-inbox", "chat-sdk-state"];

const CHECK = `do $$
declare
  v_run jsonb;
begin
  if (select count(*) from better_supabase.maintenance_jobs) <> 6 then
    raise exception 'jobs %', (select jsonb_agg(job) from better_supabase.maintenance_jobs);
  end if;
  if exists (select 1 from better_supabase.maintenance_jobs where not due) then
    raise exception 'a job that never ran is due';
  end if;

  insert into better_supabase.idempotency_keys (scope, key, request_hash, status, expires_at)
  values ('s', 'old', 'h', 'completed', now() - interval '1 hour'), ('s', 'new', 'h', 'completed', now() + interval '1 hour');

  v_run := better_supabase.maintenance();
  if jsonb_array_length(v_run) <> 6 or exists (select 1 from jsonb_array_elements(v_run) e where e ->> 'status' <> 'ok') then
    raise exception 'first run %', v_run;
  end if;
  if (select count(*) from better_supabase.idempotency_keys) <> 1 then
    raise exception 'the expired key survived';
  end if;
  if (select (result)::int from jsonb_to_recordset(v_run) as x(job text, result jsonb) where job = 'purge_idempotency_keys') <> 1 then
    raise exception 'purge result %', v_run;
  end if;

  if better_supabase.maintenance() <> '[]'::jsonb then
    raise exception 'jobs ran again before their interval';
  end if;
  if jsonb_array_length(better_supabase.maintenance('purge_webhooks')) <> 1 then
    raise exception 'a named job did not run';
  end if;
  if (select runs from better_supabase.maintenance_jobs where job = 'purge_webhooks') <> 2 then
    raise exception 'run count';
  end if;

  drop function better_supabase.purge_webhooks(interval, boolean, integer, text);
  v_run := better_supabase.maintenance(null, true);
  if jsonb_array_length(v_run) <> 6
    or (select count(*) from jsonb_array_elements(v_run) e where e ->> 'status' = 'error') <> 1
    or (select last_status from better_supabase.maintenance_jobs where job = 'purge_webhooks') <> 'error' then
    raise exception 'a failing job stopped the rest: %', v_run;
  end if;

  if better_supabase.purge_cron_run_details() <> 0 then
    raise exception 'purged run details without pg_cron';
  end if;

  -- Rows without their user: foreign keys are off for these inserts.
  set local session_replication_role = replica;
  insert into auth.sessions (id, user_id, not_after) values
    (gen_random_uuid(), gen_random_uuid(), now() - interval '4 days'),
    (gen_random_uuid(), gen_random_uuid(), now() + interval '1 day'),
    (gen_random_uuid(), gen_random_uuid(), null);
  insert into auth.refresh_tokens (id, token, user_id, revoked, updated_at) values
    (1, 'a', gen_random_uuid(), true, now() - interval '2 days'), (2, 'b', gen_random_uuid(), true, now()), (3, 'c', gen_random_uuid(), false, now() - interval '30 days');
  insert into auth.audit_log_entries (id, created_at) values (gen_random_uuid(), now() - interval '100 days');
  set local session_replication_role = origin;

  v_run := better_supabase.prune_auth_tables();
  if v_run <> '{"refreshTokens": 1, "sessions": 1, "auditLogEntries": 0}'::jsonb then
    raise exception 'prune %', v_run;
  end if;
  if (select count(*) from auth.refresh_tokens) <> 2 or (select count(*) from auth.sessions) <> 2
    or (select count(*) from auth.audit_log_entries) <> 1 then
    raise exception 'pruned a live token, session or the audit log';
  end if;
  if (better_supabase.prune_auth_tables(audit_log_older_than => interval '90 days') ->> 'auditLogEntries')::int <> 1 then
    raise exception 'the audit log was not pruned when asked';
  end if;

  if better_supabase.maintenance_scheduler() <> 'none' or better_supabase.maintenance_schedule() <> 'none' then
    raise exception 'pg_cron is not installed here';
  end if;
end;
$$;`;

describe("housekeeping", () => {
  it("installs with every block that contributes a job", () => {
    const sql = renderBlocks(BLOCKS, {})
      .map((file) => file.contents)
      .join("\n");

    for (const job of [
      "purge_rate_limits",
      "purge_idempotency_keys",
      "purge_webhooks",
      "purge_chat_state",
      "purge_cron_run_details",
      "prune_auth_tables",
    ]) {
      expect(sql).toContain(`'${job}'`);
    }
  });

  it("keeps the Auth audit log unless authAuditLogRetention sets a retention", () => {
    const sqlWith = (options?: Record<string, unknown>) =>
      renderBlocks(["housekeeping"], {
        modules: options ? { housekeeping: { options } } : {},
      })
        .map((file) => file.contents)
        .join("\n");

    expect(sqlWith()).toContain("audit_log_older_than interval default null,");
    expect(sqlWith({ authAuditLogRetention: "90 days" })).toContain(
      "audit_log_older_than interval default interval '90 days',",
    );
    expect(() => sqlWith({ authAuditLogRetention: "90" })).toThrow(
      /authAuditLogRetention.*"90 days"/u,
    );
    expect(() => sqlWith({ authAuditLogRetention: "1 hour" })).toThrow(
      /at least 1 day/u,
    );
  });

  it(
    "prunes the Auth audit log from the hourly job when a retention is set",
    { timeout: 60_000 },
    async () => {
      const files = renderBlocks(["housekeeping"], {
        modules: {
          housekeeping: { options: { authAuditLogRetention: "90 days" } },
        },
      });

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          "create schema if not exists better_supabase;",
          ...files
            .filter((file) => file.kind === "schema")
            .map((file) => file.contents),
        ],
        seed: [
          `do $$
declare
  v_run jsonb;
begin
  insert into auth.audit_log_entries (id, created_at) values
    (gen_random_uuid(), now() - interval '100 days'), (gen_random_uuid(), now() - interval '10 days');
  v_run := better_supabase.maintenance('prune_auth_tables');
  if (v_run -> 0 -> 'result' ->> 'auditLogEntries')::int <> 1
    or (select count(*) from auth.audit_log_entries) <> 1 then
    raise exception 'the hourly job did not keep 90 days: %', v_run;
  end if;
  insert into auth.audit_log_entries (id, created_at) values (gen_random_uuid(), now() - interval '100 days');
  if (better_supabase.prune_auth_tables(audit_log_older_than => null) ->> 'auditLogEntries')::int <> 0 then
    raise exception 'an explicit null did not turn the audit log pruning off';
  end if;
end;
$$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );

  it(
    "runs due jobs once, records failures and reports the scheduler",
    { timeout: 60_000 },
    async () => {
      const files = renderBlocks(BLOCKS, {});

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          "create schema if not exists better_supabase;",
          ...files
            .filter((file) => file.kind === "schema")
            .map((file) => file.contents),
        ],
        seed: [CHECK],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
