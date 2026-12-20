import { describe, expect, it } from "vitest";

import {
  compareSqlLayouts,
  extractSqlObjects,
  groupStatementsByOwner,
  moduleDir,
  renderBlocks,
  routineFamilyOf,
  structuredObjectPath,
} from "../../src/sql/index.ts";
import { moduleFilePaths, modulePath } from "../../src/sql/paths.ts";

describe("structured SQL metadata and layout paths", () => {
  it("retains schema, object identity, signature, owner, and dependencies", () => {
    const sql = `
create table if not exists "better_supabase"."milestones" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "project_id" uuid not null references "better_supabase"."projects" ("id") on delete cascade
);
create index if not exists milestones_tenant_idx on "better_supabase"."milestones" ("tenant_id", "project_id");
alter table "better_supabase"."milestones" enable row level security;
grant select on "better_supabase"."milestones" to authenticated;
create policy milestones_read on "better_supabase"."milestones" for select to authenticated using (true);

create or replace function "better_supabase"."page_milestones"(project uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb)
  from "better_supabase"."milestones" x
  where x."project_id" = page_milestones.project;
$$;
grant execute on function "better_supabase"."page_milestones"(uuid) to authenticated;
`;

    const objects = extractSqlObjects(sql);
    const table = objects.find((entry) => entry.kind === "table");
    const index = objects.find((entry) => entry.kind === "index");
    const policy = objects.find((entry) => entry.kind === "policy");

    const tableGrant = objects.find(
      (entry) =>
        entry.kind === "grant" &&
        entry.owner === "table:better_supabase.milestones",
    );

    const fn = objects.find((entry) => entry.kind === "function");

    const fnGrant = objects.find(
      (entry) =>
        entry.kind === "grant" &&
        entry.owner === "function:better_supabase.page_milestones(uuid)",
    );

    expect(table).toMatchObject({
      schema: "better_supabase",
      kind: "table",
      identity: "table:better_supabase.milestones",
    });
    expect(table?.dependencies).toContain("table:better_supabase.projects");

    expect(index).toMatchObject({
      kind: "index",
      owner: "table:better_supabase.milestones",
    });
    expect(policy?.owner).toBe("table:better_supabase.milestones");
    expect(tableGrant?.owner).toBe("table:better_supabase.milestones");

    expect(fn).toMatchObject({
      schema: "better_supabase",
      kind: "function",
      signature: "better_supabase.page_milestones(uuid)",
      family: "milestones",
    });
    expect(fn?.dependencies).toContain("table:better_supabase.milestones");
    expect(fnGrant?.owner).toBe(
      "function:better_supabase.page_milestones(uuid)",
    );

    const groups = groupStatementsByOwner(objects);

    const tableGroup = groups.find(
      (group) => group.targetKind === "table" && group.name === "milestones",
    );

    const routineGroup = groups.find(
      (group) => group.targetKind === "routine" && group.name === "milestones",
    );

    expect(tableGroup?.statements.map((entry) => entry.kind)).toEqual([
      "table",
      "index",
      "table",
      "grant",
      "policy",
    ]);
    expect(routineGroup?.statements.map((entry) => entry.kind)).toEqual([
      "function",
      "grant",
    ]);
  });

  it("produces stable block and schema folders without numeric prefixes", () => {
    const mod = { name: "tasks", order: 91 };
    const layout = { dir: "supabase/schemas/_better_supabase" };

    expect(moduleDir(mod, layout)).toBe(
      "supabase/schemas/_better_supabase/tasks",
    );
    expect(
      structuredObjectPath(mod, layout, {
        schema: "better_supabase",
        kind: "table",
        name: "milestones",
      }),
    ).toBe(
      "supabase/schemas/_better_supabase/tasks/better_supabase/tables/milestones.sql",
    );
    expect(
      structuredObjectPath(mod, layout, {
        schema: "better_supabase",
        kind: "routine",
        name: "milestones",
      }),
    ).toBe(
      "supabase/schemas/_better_supabase/tasks/better_supabase/routines/milestones.sql",
    );
    expect(modulePath(mod as never, layout)).toMatch(
      /^supabase\/schemas\/_better_supabase\/900_better_supabase_\d+_tasks\.sql$/,
    );
  });

  it("renders structured folders for declarative projects and keeps ordered files for migrations", () => {
    const flat = renderBlocks(["invitations"], {
      dir: "supabase/schemas/_better_supabase",
    });

    const structured = renderBlocks(["invitations"], {
      dir: "supabase/schemas/_better_supabase",
      fileLayout: "structured",
    });

    const migration = renderBlocks(["invitations"], {
      dir: "supabase/migrations",
      fileLayout: "structured",
      rerunnable: true,
    });

    const structuredInvitations = structured.filter(
      (file) => file.kind === "schema" && file.path.includes("/invitations/"),
    );

    expect(structuredInvitations.length).toBeGreaterThan(1);
    expect(
      structuredInvitations.some((file) =>
        file.path.endsWith("/tables/invitations.sql"),
      ),
    ).toBe(true);
    expect(
      structuredInvitations.some((file) => file.path.includes("/routines/")),
    ).toBe(true);
    expect(
      structuredInvitations.every((file) => (file.objects?.length ?? 0) > 0),
    ).toBe(true);

    const migrationInvitations = migration.filter(
      (file) => file.kind === "schema" && file.path.includes("invitations"),
    );

    expect(migrationInvitations).toHaveLength(1);
    expect(migrationInvitations[0]?.path).toMatch(
      /^supabase\/migrations\/900_better_supabase_\d+_invitations\.sql$/,
    );

    const report = compareSqlLayouts(flat, structured);

    expect(report.equivalent).toBe(true);
    expect(report.objects.every((entry) => entry.change === "moved")).toBe(
      true,
    );
    expect(report.objects.length).toBeGreaterThan(0);
    expect(report.grants.every((entry) => entry.change === "moved")).toBe(true);
    expect(report.indexes.every((entry) => entry.change === "moved")).toBe(
      true,
    );
    expect(report.dependencies).toEqual([]);
  });

  it("extracts and groups views, procedures, triggers, revokes, comments, types, and schema statements", () => {
    const sql = `
create schema if not exists "app";
create extension if not exists "pgcrypto";
create type "app"."item_status" as enum ('open', 'closed');
create domain "app"."short_code" as text check (length(value) <= 16);
create sequence if not exists "app"."item_seq";
create table if not exists "app"."items" (
  "id" uuid primary key,
  "status" "app"."item_status" not null
);
create view "app"."open_items" as select "id" from "app"."items" where "status" = 'open';
create materialized view "app"."closed_items" as select "id" from "app"."items" where "status" = 'closed';
grant select on table "app"."open_items" to authenticated;
revoke all on table "app"."items" from anon;
create procedure "app"."archive_items"() language sql as $$ delete from "app"."items" where "status" = 'closed'; $$;
grant execute on procedure "app"."archive_items"() to authenticated;
create trigger items_touch before update on app.items for each row execute function app.touch_items();
drop trigger if exists items_touch on app.items;
create event trigger et_audit on ddl_command_end execute function app.touch_items();
comment on table "app"."items" is 'Items table';
comment on column "app"."items"."id" is 'Primary key';
comment on view "app"."open_items" is 'Open items view';
comment on function "app"."touch_items"() is 'Touch trigger function';
comment on procedure "app"."archive_items"() is 'Archive items procedure';
comment on policy items_read on app.items is 'Items policy';
comment on trigger items_touch on app.items is 'Items trigger';
do $$ begin perform 1; end $$;
`;

    const objects = extractSqlObjects(sql);
    const kinds = new Set(objects.map((entry) => entry.kind));

    expect(kinds.has("schema")).toBe(true);
    expect(kinds.has("extension")).toBe(true);
    expect(kinds.has("type")).toBe(true);
    expect(kinds.has("sequence")).toBe(true);
    expect(kinds.has("table")).toBe(true);
    expect(kinds.has("view")).toBe(true);
    expect(kinds.has("procedure")).toBe(true);
    expect(kinds.has("trigger")).toBe(true);
    expect(kinds.has("grant")).toBe(true);
    expect(kinds.has("revoke")).toBe(true);
    expect(kinds.has("comment")).toBe(true);

    const groups = groupStatementsByOwner(objects);

    expect(groups.some((group) => group.targetKind === "view")).toBe(true);
    expect(groups.some((group) => group.targetKind === "routine")).toBe(true);
    expect(groups.some((group) => group.targetKind === "schema")).toBe(true);

    expect(routineFamilyOf("")).toBe("routines");
    expect(routineFamilyOf("helper")).toBe("helper");
    expect(routineFamilyOf("bsb_create_items")).toBe("items");
    expect(routineFamilyOf("items_custom_helper")).toBe("items");

    const mod = { name: "tasks" };
    const layout = { dir: "supabase/schemas/_better_supabase" };

    expect(
      structuredObjectPath(mod, layout, {
        schema: "app",
        kind: "view",
        name: "open_items",
      }),
    ).toBe("supabase/schemas/_better_supabase/tasks/app/views/open_items.sql");
    expect(
      structuredObjectPath(mod, layout, {
        schema: "app",
        kind: "schema",
        name: "schema",
      }),
    ).toBe("supabase/schemas/_better_supabase/tasks/app/schema.sql");

    const paths = moduleFilePaths(["invitations"], layout);

    expect(paths.get("invitations")).toContain("invitations.sql");
  });

  it("reports added, removed, modified objects, grants, indexes, and dependency changes", () => {
    const before = [
      {
        module: "demo",
        kind: "schema" as const,
        path: "supabase/schemas/demo.sql",
        contents: [
          'create table "public"."a" ("id" uuid primary key);',
          'create table "public"."b" ("id" uuid primary key, "a_id" uuid references "public"."a"("id"));',
          'create index "b_a_idx" on "public"."b" ("a_id");',
          'grant select on "public"."b" to authenticated;',
        ].join("\n"),
      },
    ];

    const after = [
      {
        module: "demo",
        kind: "schema" as const,
        path: "supabase/schemas/demo_v2.sql",
        contents: [
          'create table "public"."c" ("id" uuid primary key);',
          'create table "public"."b" ("id" uuid primary key, "c_id" uuid references "public"."c"("id"));',
          'create index "b_c_idx" on "public"."b" ("c_id");',
          'grant insert on "public"."b" to authenticated;',
        ].join("\n"),
      },
    ];

    const report = compareSqlLayouts(before, after);

    expect(report.equivalent).toBe(false);
    expect(report.objects.some((entry) => entry.change === "added")).toBe(true);
    expect(report.objects.some((entry) => entry.change === "removed")).toBe(
      true,
    );
    expect(report.objects.some((entry) => entry.change === "changed")).toBe(
      true,
    );
    expect(report.indexes.some((entry) => entry.change === "added")).toBe(true);
    expect(report.indexes.some((entry) => entry.change === "removed")).toBe(
      true,
    );
    expect(report.grants.length).toBeGreaterThan(0);
    expect(report.dependencies.some((entry) => entry.change === "added")).toBe(
      true,
    );
    expect(
      report.dependencies.some((entry) => entry.change === "removed"),
    ).toBe(true);
    expect(report.reasons.length).toBeGreaterThan(0);
  });
});
