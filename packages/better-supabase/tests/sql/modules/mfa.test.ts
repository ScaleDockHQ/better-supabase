import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  names: readonly string[],
  layout: Parameters<typeof renderBlocks>[1],
): string =>
  renderBlocks(names, layout)
    .map((file) => file.contents)
    .join("\n");

const on = { mfa: { options: { signInPolicies: true } } };
const TENANTS = ["organizations", "permissions", "mfa"];

describe("the mfa module's sign-in policies", () => {
  it("are off by default", () => {
    const sql = sqlOf(TENANTS, {});

    expect(sql).toContain("function better_supabase.mfa_satisfied()");
    expect(sql).not.toContain("sign_in_policies");
    expect(sql).not.toContain("sign_in_satisfied");
  });

  it("need the memberships and permissions modules", () => {
    expect(() => sqlOf(["mfa"], { modules: on })).toThrow(
      "it needs the memberships module",
    );
  });

  it("refuse require_sso without the sso module", () => {
    const refusal = "Requiring single sign-on needs the sso block";

    expect(sqlOf(TENANTS, { modules: on })).toContain(refusal);

    const withSso = sqlOf([...TENANTS, "sso"], { modules: on });

    expect(withSso).not.toContain(refusal);
    expect(withSso).toContain("a.entry ->> 'method' = 'sso/saml'");
  });

  it("make can() ask for the session of the tenant", () => {
    expect(sqlOf(TENANTS, { modules: on })).toMatch(
      /function better_supabase\.can\([\s\S]+?and better_supabase\.sign_in_satisfied\(/,
    );
  });

  it("add the tenant check to the policies of tables with a tenant column", () => {
    const sql = sqlOf(TENANTS, {
      tenantColumn: "organization_id",
      declaredTables: ["public.notes", "public.countries"],
      declaredColumns: {
        "public.notes": ["id", "organization_id"],
        "public.countries": ["code"],
      },
      modules: { mfa: { options: { signInPolicies: true, policies: true } } },
    });

    const policyOf = (table: string): string =>
      new RegExp(
        String.raw`create policy [^;]+ on "public"\."${table}"[^;]+;`,
      ).exec(sql)![0];

    expect(policyOf("notes")).toContain("sign_in_blocked_ids()");
    expect(policyOf("countries")).not.toContain("sign_in_blocked_ids()");
  });
});
