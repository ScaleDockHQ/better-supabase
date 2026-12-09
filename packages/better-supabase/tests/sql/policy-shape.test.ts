import { describe, expect, it } from "vitest";

import { createPolicy } from "../../src/sql/emit/policy.ts";
import {
  indexFriendlyPolicy,
  setMemberships,
  withoutUnindexedArrays,
} from "../../src/sql/policy-shape.ts";

describe("indexFriendlyPolicy", () => {
  it("writes a set membership test as an array the planner can index", () => {
    expect(
      indexFriendlyPolicy(
        `"tenant_id" in (select better_supabase.tenant_ids_with('notes.read'))`,
      ),
    ).toBe(
      `"tenant_id" = any(array(select better_supabase.tenant_ids_with('notes.read')))`,
    );

    expect(
      indexFriendlyPolicy(
        "d.tenant in (select better_supabase.member_organization_ids()) or x.\"Owner\" in (select app.ids(('a')::text, 2))",
      ),
    ).toBe(
      "d.tenant = any(array(select better_supabase.member_organization_ids())) or x.\"Owner\" = any(array(select app.ids(('a')::text, 2)))",
    );
  });

  it("leaves forms the rewrite would change alone", () => {
    for (const expression of [
      "tenant not in (select better_supabase.member_organization_ids())",
      "tenant in (select t from better_supabase.tenant_ids_with('a') t)",
      "tenant::text in (select x::text from better_supabase.tenant_ids_with('a') x)",
      "(tenant, kind) in (select g.tenant, g.kind from better_supabase.portal_subjects('read') g)",
      "tenant in (select better_supabase.ids() where true)",
      "status in ('a', 'b')",
      "not (tenant in (select better_supabase.member_organization_ids()))",
      "not tenant in (select better_supabase.member_organization_ids())",
    ]) {
      expect(indexFriendlyPolicy(expression)).toBe(expression);
    }
  });

  it("finds each test with its column and call", () => {
    expect(
      setMemberships(
        "(organization_id IN ( SELECT authz.allowed_organization_ids('k'::text) AS allowed_organization_ids))",
      ),
    ).toMatchObject([
      {
        column: "organization_id",
        call: "authz.allowed_organization_ids('k'::text)",
      },
    ]);

    expect(
      setMemberships(
        "organization_id in (select authz.allowed_organization_ids('k'))",
      ),
    ).toMatchObject([
      {
        column: "organization_id",
        call: "authz.allowed_organization_ids('k')",
      },
    ]);
  });

  it("is what every generated policy uses", () => {
    expect(
      createPolicy({
        name: "notes_read",
        table: "public.notes",
        permissive: true,
        command: "select",
        roles: ["authenticated"],
        using:
          "organization_id in (select better_supabase.tenant_ids_with('notes.read'))",
        check: null,
      }),
    ).toContain(
      "using (organization_id = any(array(select better_supabase.tenant_ids_with('notes.read'))))",
    );
  });
});

describe("withoutUnindexedArrays", () => {
  const SQL = `create policy app_read on "public"."notes" for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('notes.read'))));
create policy block_read on "better_supabase"."tags" for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('tags.read'))));`;

  it("writes the hashed form back on an app table no index leads with", () => {
    const out = withoutUnindexedArrays(SQL, ["public.notes"]);

    expect(out).toContain(
      `"tenant_id" in (select better_supabase.tenant_ids_with('notes.read'))`,
    );
    expect(out).toContain(
      `"tenant_id" = any(array(select better_supabase.tenant_ids_with('tags.read')))`,
    );
  });

  it("keeps the array form when the app or the module has the index", () => {
    expect(
      withoutUnindexedArrays(SQL, ["public.notes"], {
        "public.notes": [{ columns: ["tenant_id", "created_at"] }],
      }),
    ).toBe(SQL);
    expect(
      withoutUnindexedArrays(
        `create index if not exists notes_tenant_idx on "public"."notes" ("tenant_id");\n${SQL}`,
        ["public.notes"],
      ),
    ).not.toContain(" in (select");
  });

  it("counts the index behind a primary key or unique constraint", () => {
    const keyed = (schema: string) =>
      withoutUnindexedArrays(SQL, ["public.notes"], {}, schema);

    expect(
      keyed(`create table public.notes (
  id uuid primary key,
  tenant_id uuid not null,
  constraint notes_tenant_key unique (tenant_id, id)
);`),
    ).toBe(SQL);
    expect(
      keyed(`create table public.notes (
  tenant_id uuid primary key
);`),
    ).toBe(SQL);
    expect(
      keyed(
        "alter table only public.notes add constraint notes_pkey primary key (tenant_id, id);",
      ),
    ).toBe(SQL);
    expect(
      keyed(`create table public.notes (
  id uuid primary key,
  tenant_id uuid not null,
  constraint notes_key unique (id, tenant_id)
);`),
    ).toContain(`"tenant_id" in (select`);
  });
});
