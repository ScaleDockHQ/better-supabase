import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { DATABASE_POLICY_TRIGGERS } from "../../../src/sql/modules/database-policies.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const render = (enforce: boolean): string[] =>
  renderBlocks(["database-policies"], {
    modules: { "database-policies": { options: { enforce } } },
  })
    .filter((file) => file.kind === "schema")
    .map((file) => file.contents);

/** The module's own file, without the shared ones before it. */
const moduleSql = (enforce: boolean): string => render(enforce).at(-1) ?? "";

const SETUP = `
create schema app;
create table app.notes (id int primary key, title text, code varchar(20), amount int);
alter table app.notes enable row level security;
alter table app.notes force row level security;
create policy own on app.notes for select to authenticated using (id = 1);
create policy tenant on app.notes as restrictive for select to authenticated, anon using (id < 9);
create view app.note_list with (security_invoker = true) as select * from app.notes;
grant select on app.note_list to anon;
create function app.total() returns int language sql as 'select 1';
create type app.pair as (x int, y int);
insert into app.notes values (1, 'x', 'y', 2);
`;

const LOSS = "DATABASE_POLICY_DATA_LOSS";
const ACCESS = "DATABASE_POLICY_ACCESS_WIDENING";

let connection: PgliteConnection | undefined;

/** Runs `sql` in a transaction that is rolled back; the hint of its refusal. */
async function refusal(sql: string): Promise<string | undefined> {
  await connection?.driver.exec("begin");

  try {
    await connection?.driver.exec(sql);

    return undefined;
  } catch (error) {
    return error instanceof Error && "hint" in error
      ? String(error.hint ?? error.message)
      : String(error);
  } finally {
    await connection?.driver.exec("rollback");
  }
}

const record = async (loss: string, access: string): Promise<void> => {
  await connection?.driver.exec(
    `insert into better_supabase.database_policies (data_loss, access_widening) values ('${loss}', '${access}')
     on conflict (id) do update set data_loss = excluded.data_loss, access_widening = excluded.access_widening`,
  );
};

describe("database-policies SQL", () => {
  it("adds the triggers with options.enforce only", () => {
    expect(moduleSql(false)).toContain("better_supabase.database_policies");
    expect(moduleSql(false)).not.toContain("create event trigger");

    for (const trigger of DATABASE_POLICY_TRIGGERS) {
      expect(moduleSql(true)).toContain(`create event trigger ${trigger} on`);
    }
  });

  it("grants the table to nobody", () => {
    expect(moduleSql(false)).toContain(
      "revoke all on better_supabase.database_policies from service_role;",
    );
    expect(moduleSql(true)).not.toMatch(/^grant /mu);
  });
});

describe("database-policies on Postgres", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    await migrateLite(connection, [...render(true), SETUP]);
  });

  afterAll(async () => {
    await connection?.close();
  });

  describe("with both protections forbidden", () => {
    beforeEach(() => record("forbidden", "forbidden"));

    it.each([
      "drop table app.notes cascade",
      "alter table app.notes drop column amount cascade",
      "drop schema app cascade",
      "alter type app.pair drop attribute y",
      "drop view app.note_list; alter table app.notes alter amount type smallint",
      "drop view app.note_list; alter table app.notes alter code type varchar(5)",
      "do $$ begin execute 'drop table app.notes cascade'; end $$",
      "begin; savepoint a; alter table app.notes drop column amount cascade",
    ])("refuses the data loss of %s", async (sql) => {
      expect(await refusal(sql)).toBe(LOSS);
    });

    it.each([
      "alter table app.notes disable row level security",
      "alter table app.notes no force row level security",
      "drop policy own on app.notes",
      "drop policy tenant on app.notes",
      "create policy every on app.notes for select using (true)",
      "alter policy own on app.notes using (true)",
      "alter policy own on app.notes to public",
      "alter policy tenant on app.notes to authenticated",
      "grant select on app.notes to anon",
      "grant select (title) on app.notes to authenticated",
      "grant usage on schema app to anon",
      "revoke execute on function app.total() from public; grant execute on function app.total() to public",
      "alter function app.total() security definer",
      "alter view app.note_list reset (security_invoker)",
      "create or replace view app.note_list as select * from app.notes",
      "alter default privileges in schema app grant select on tables to anon",
      "create view app.all_notes as select * from app.notes; grant select on app.all_notes to anon",
      "do $$ begin execute 'grant select on app.notes to anon'; end $$",
    ])("refuses the wider access of %s", async (sql) => {
      expect(await refusal(sql)).toBe(ACCESS);
    });

    it.each([
      "alter table app.notes add column body text default 'x'",
      "alter table app.notes rename column title to name",
      "drop view app.note_list; alter table app.notes alter amount type bigint",
      "drop view app.note_list; alter table app.notes alter code type text",
      "alter policy own on app.notes rename to mine",
      "alter policy tenant on app.notes to public",
      "create policy few on app.notes as restrictive for select using (id < 5)",
      "create or replace function app.total() returns int language sql as 'select 2'",
      "grant select on app.notes to service_role",
      "revoke select on app.note_list from anon",
      "drop view app.note_list",
      "create index on app.notes (title)",
      "create temp table scratch (id int, extra int); alter table scratch drop column extra; drop table scratch",
      `create table app.tags (id int, name text);
       alter table app.tags enable row level security;
       create policy read on app.tags for select to authenticated using (true);
       grant select on app.tags to authenticated;
       alter table app.tags drop column name;
       drop table app.tags`,
      "delete from app.notes",
      "truncate app.notes",
    ])("lets %s through", async (sql) => {
      expect(await refusal(sql)).toBeUndefined();
    });
  });

  it("judges each protection on its own", async () => {
    await record("forbidden", "consent");

    expect(await refusal("grant select on app.notes to anon")).toBeUndefined();
    expect(await refusal("drop table app.notes cascade")).toBe(LOSS);

    await record("permitted", "forbidden");

    expect(await refusal("drop table app.notes cascade")).toBeUndefined();
    expect(await refusal("drop policy own on app.notes")).toBe(ACCESS);
  });

  it("refuses nothing while no protection is forbidden", async () => {
    await record("consent", "consent");

    expect(await refusal("drop table app.notes cascade")).toBeUndefined();
    expect(await refusal("drop policy own on app.notes")).toBeUndefined();
    // Uninstalling: the triggers go with their functions.
    expect(
      await refusal(
        "drop schema better_supabase cascade; create table app.after (id int); drop table app.after",
      ),
    ).toBeUndefined();
  });

  it("holds the values to the ones the CLI knows", async () => {
    await expect(record("maybe", "consent")).rejects.toThrow(/check/u);
  });
});
