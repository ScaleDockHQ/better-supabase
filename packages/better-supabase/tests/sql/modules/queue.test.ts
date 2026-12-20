import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const jobs = (options?: Readonly<Record<string, unknown>>) =>
  moduleBody("queue", options ? { modules: { queue: { options } } } : {})!;

describe("queue block", () => {
  it("defaults to pgmq and pg_cron", () => {
    const sql = jobs();

    expect(sql).toContain("create extension if not exists pgmq;");
    expect(sql).toContain("to_regprocedure('cron.schedule(text, text, text)')");
    expect(sql).toContain("to_regprocedure('cron.unschedule(text)')");
    expect(sql).not.toMatch(/(return|perform) cron\./);
    expect(sql).not.toContain("job_messages");
    expect(sql).not.toContain("job_schedules");
    expect(sql).toContain(
      "grant execute on function better_supabase.ensure_job_queue(text) to service_role;",
    );
  });

  it("renders the table backend without pgmq", () => {
    const sql = jobs({ backend: "table" });

    expect(sql).not.toContain("create extension if not exists pgmq");
    expect(sql).not.toMatch(/pgmq\.\w/);
    expect(sql).toContain('create table "better_supabase"."job_messages"');
    expect(sql).toContain("for update skip locked");
    expect(sql).not.toContain("ensure_job_queue");
  });

  it("renders the drain scheduler with a schedules table", () => {
    const sql = jobs({ scheduler: "drain" });

    expect(sql).toContain('create table "better_supabase"."job_schedules"');
    expect(sql).toContain("pg_timezone_names");
    expect(sql).not.toContain("cron.schedule(");
  });

  it("keeps one function contract for every option", () => {
    const signatures = (sql: string) =>
      [...sql.matchAll(/create or replace function (better_supabase\.\w+)/g)]
        .map((match) => match[1])
        .filter((name) => !/index_job_queue|ensure_job_queue/.test(name!))
        .toSorted((a, b) => a!.localeCompare(b!));

    const pgmq = signatures(jobs());

    expect(signatures(jobs({ backend: "table", scheduler: "drain" }))).toEqual(
      pgmq,
    );
  });

  it("rejects unknown options", () => {
    expect(() => jobs({ backend: "redis" })).toThrow(/backend/);
    expect(() => jobs({ scheduler: "cron" })).toThrow(/scheduler/);
  });

  it("notifies better_supabase_work once per queue an insert statement touched", () => {
    expect(jobs({ backend: "table" })).toContain(
      `perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', q.queue)::text)
  from (select distinct n."queue" as queue from new_rows n) q;`,
    );
    expect(jobs()).toContain(
      "after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)",
    );
  });

  it("orders the table backend's ready index like its claim, and vacuums it like pgmq's", () => {
    const sql = jobs({ backend: "table" });

    const settings =
      "autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000";

    expect(sql).toContain(
      'on "better_supabase"."job_messages" ("queue", "visible_at", "id") where "archived_at" is null;',
    );
    expect(sql).toContain('order by m."visible_at", m."id"');
    expect(sql).toContain(
      `alter table "better_supabase"."job_messages" set (${settings});`,
    );
    expect(jobs()).toContain(`'alter table pgmq.%I set (${settings})'`);
  });

  it("drops the table backend's old ready index when it upgrades from 17", () => {
    const step = (backend: string) =>
      upgradePlan([{ module: "queue", version: 17 }], {
        modules: { queue: { options: { backend } } },
      })[0]!.steps.find((each) => each.from === 17)!;

    expect(step("table").sql).toBe(
      'drop index if exists "better_supabase"."job_messages_ready_idx";',
    );
    expect(step("pgmq").sql).toBe("");
  });

  it("claims table-backend jobs through indexable conditions", () => {
    const sql = jobs({ backend: "table" });

    expect(sql).toContain(
      `generated always as (coalesce(("message" ->> 'max_attempts')::integer, 5)) stored;`,
    );
    expect(sql).toContain(
      'where "archived_at" is null and "attempts" >= "max_attempts";',
    );
    expect(sql).toContain(
      'm."visible_at" <= v_now\n    and m."attempts" >= m."max_attempts";',
    );
    expect(sql).not.toContain(
      '"archived_at" is null and m."visible_at" <= clock_timestamp()\n',
    );
    expect(sql).toContain(
      'm."archived_at" < now() - least(older_than, dead_older_than)',
    );
  });

  it("keeps a tenant per drain schedule and refuses one under pg_cron", () => {
    const drain = jobs({ scheduler: "drain" });

    expect(drain).toContain(
      'alter table "better_supabase"."job_schedules" add column "tenant" text;',
    );
    expect(drain).toContain(
      "create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)",
    );
    expect(drain).toContain('where s."tenant" = unschedule_tenant.tenant');

    const cron = jobs();

    expect(cron).toContain("pg_cron schedules have no tenant");
    expect(cron).toContain("to_regclass('cron.job')");
    expect(cron).toContain("from %s j where $1 is null");
    expect(cron).not.toContain("from cron.job");
  });

  it("dead-letters lost last attempts, jitters retries and replays dead letters", () => {
    for (const backend of ["pgmq", "table"]) {
      const sql = moduleBody("queue", {
        modules: { queue: { options: { backend } } },
      })!;

      expect(sql).toContain("The lease ran out on the last attempt");
      expect(sql).toContain(
        "1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer",
      );
      expect(sql).toContain("dead_older_than interval default '30 days'");
      expect(sql).toContain(
        "function better_supabase.replay_dead_job(queue text, job_id bigint)",
      );
      expect(sql).toContain(
        "grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;",
      );
    }

    expect(moduleBody("queue", {})).toContain(
      "perform pgmq.set_vt(queue, job_id, lease);",
    );
  });

  it("archives every lost last attempt of a claim in one call", () => {
    const sql = jobs();

    expect(sql).toContain("dead := dead || r.msg_id;");
    expect(sql).toContain("where msg_id = any ($1)");
    expect(sql).toContain("perform pgmq.archive(queue, dead);");
    expect(sql).not.toContain("perform pgmq.archive(queue, r.msg_id);");
  });

  it("indexes vt, dead-letter archive rows and archived_at in index_job_queue", () => {
    const sql = jobs();

    expect(sql).toContain(`q_' || queue || '_vt_idx`);
    expect(sql).toContain(`a_' || queue || '_dead_idx`);
    expect(sql).toContain(`where message ? ''dead''`);
    expect(sql).toContain(`a_' || queue || '_archived_at_idx`);
  });
});
