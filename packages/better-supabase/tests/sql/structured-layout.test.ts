import { describe, expect, it } from "vitest";

import {
  compareSqlLayouts,
  extractSqlObjects,
  groupStatementsByOwner,
  moduleDir,
  renderBlocks,
  structuredObjectPath,
} from "../../src/sql/index.ts";
import { modulePath } from "../../src/sql/paths.ts";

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
});
