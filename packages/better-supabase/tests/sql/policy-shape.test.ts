import { describe, expect, it } from "vitest";

import { createPolicy } from "../../src/sql/emit/policy.ts";
import {
  indexFriendlyPolicy,
  setMemberships,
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
    ]) {
      expect(indexFriendlyPolicy(expression)).toBe(expression);
    }
  });

  it("finds each test with its column and call", () => {
    expect(
      setMemberships(
        "(organization_id IN ( SELECT permdock.permitted_organization_ids('k'::text) AS permitted_organization_ids))",
      ),
    ).toMatchObject([
      {
        column: "organization_id",
        call: "permdock.permitted_organization_ids('k'::text)",
      },
    ]);

    expect(
      setMemberships(
        "organization_id in (select permdock.permitted_organization_ids('k'))",
      ),
    ).toMatchObject([
      {
        column: "organization_id",
        call: "permdock.permitted_organization_ids('k')",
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
