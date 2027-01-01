import { describe, expect, it } from "vitest";

import { sqlEffects } from "../../src/cli/sql-effects.ts";

const kinds = async (sql: string): Promise<string> => {
  const effects = await sqlEffects(sql);

  return (["schema", "dataLoss", "accessWidening", "opaque", "policy"] as const)
    .filter((key) => effects[key].length > 0)
    .join(" ");
};

describe("sqlEffects", () => {
  it.each([
    ["select 1", ""],
    ["insert into t values (1)", ""],
    ["update t set a = 1", ""],
    ["vacuum t", ""],
    ["set statement_timeout = 0", ""],
    ["select * into t2 from t", "schema"],
    ["create table t (id int)", "schema"],
    ["create index i on t (id)", "schema"],
    ["comment on table t is 'x'", "schema"],
    ["drop function f()", "schema"],
    ["drop index i", "schema"],
    ["do $$ begin end $$", "opaque"],
    ["call p()", "opaque"],
    ["execute s", "opaque"],
  ])("reads %s as %j", async (sql, expected) => {
    expect(await kinds(sql)).toBe(expected);
  });

  it.each([
    "drop table t",
    "drop schema s cascade",
    "drop materialized view v",
    "drop extension hstore",
    "drop owned by r",
    "alter table t drop column a",
    "alter table t add column b int, drop column a",
    "alter table t alter column a type int",
  ])("counts %s as data loss", async (sql) => {
    expect(await kinds(sql)).toBe("schema dataLoss");
  });

  it.each([
    "truncate t",
    "delete from t where a = 1",
    "with gone as (delete from t returning *) insert into u select * from gone",
    "explain analyze delete from t",
  ])("counts %s as data loss without a schema change", async (sql) => {
    expect(await kinds(sql)).toBe("dataLoss");
  });

  it.each([
    "drop policy p on t",
    "create policy p on t for select using (true)",
    "alter policy p on t to anon",
    "alter table t disable row level security",
    "alter table t no force row level security",
    "alter view v reset (security_invoker)",
    "alter view v set (security_invoker = false)",
    "create view v as select 1",
    "create view v with (security_invoker = off) as select 1",
    "create view v with (security_invoker = 0) as select 1",
    "create materialized view v as select 1",
    "grant select on t to anon",
    "grant select (a) on t to authenticated",
    "grant all on all tables in schema public to public",
    "grant execute on function f() to anon",
    "grant usage on schema s to authenticated",
    "grant admin to authenticated",
    "alter default privileges in schema public grant select on tables to anon",
    "create function f() returns int language sql security definer as 'select 1'",
    "alter function f() security definer",
    "alter role app bypassrls",
    "create role app superuser",
  ])("counts %s as access widening", async (sql) => {
    expect(await kinds(sql)).toBe("schema accessWidening");
  });

  it.each([
    "create policy p on t as restrictive for select using (true)",
    "alter table t enable row level security",
    "alter table t force row level security",
    "alter table t set (fillfactor = 70)",
    "alter view v set (security_invoker = true)",
    "alter view v set (security_barrier = true)",
    "create view v with (security_invoker) as select 1",
    "create view v with (security_invoker = 1) as select 1",
    "create view v with (security_invoker = yes) as select 1",
    "revoke select on t from anon",
    "revoke admin from authenticated",
    "grant select on t to service_role",
    "alter default privileges in schema public revoke select on tables from anon",
    "create function f() returns int language sql security invoker as 'select 1'",
    "alter role app nobypassrls",
    `create table t (id int);
     alter table t enable row level security;
     create policy p on t for select using (true);
     alter policy p on t using (false);
     grant select on t to anon`,
  ])("does not count %s", async (sql) => {
    expect(await kinds(sql)).toBe("schema");
  });

  it.each([
    [
      "update better_supabase.database_policies set data_loss = 'permitted'",
      "policy",
    ],
    [
      "with x as (update better_supabase.database_policies set data_loss = 'permitted' returning 1) select * from x",
      "policy",
    ],
    [
      "alter table better_supabase.database_policies disable trigger all",
      "schema policy",
    ],
    ["drop table better_supabase.database_policies", "schema dataLoss policy"],
    ["drop event trigger bsb_database_policy_drop", "schema policy"],
    ["alter event trigger bsb_database_policy_drop disable", "schema policy"],
    ["set session_replication_role = replica", "policy"],
    ["select * from better_supabase.database_policies", ""],
  ])("notices what changes the policy: %s", async (sql, expected) => {
    expect(await kinds(sql)).toBe(expected);
  });

  it("names a statement by its first line, without comments", async () => {
    const { dataLoss } = await sqlEffects(
      `-- é: old copy\ndrop table t;\n/* x */\nselect 1;\nalter table ${"a".repeat(120)}\n  drop column b;`,
    );

    expect(dataLoss).toEqual([
      "drop table t",
      `${`alter table ${"a".repeat(120)}`.slice(0, 100)}...`,
    ]);
  });
});
