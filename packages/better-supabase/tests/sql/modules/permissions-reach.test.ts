import { describe, expect, it } from "vitest";

import type { BlockSqlAccessProvider } from "../../../src/sql/module-types.ts";

import { moduleBody } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";

const provider = (accessProvider: BlockSqlAccessProvider = moduleProvider) =>
  moduleBody("permissions", {
    modules: { permissions: { model: "provider" } },
    accessProvider,
  })!;

const reaching: BlockSqlAccessProvider = {
  ...moduleProvider,
  functions: {
    ...moduleProvider.functions,
    idsReaching: "authz.reachable_{scope}({permission})",
  },
};

describe("can_reach", () => {
  it("answers as can() without the provider's idsReaching", () => {
    const sql = provider();

    expect(sql).toContain(
      "create or replace function better_supabase.can_reach(scope text, scope_id uuid, permission text)",
    );
    expect(sql).toMatch(
      /function better_supabase\.can_reach[\s\S]*?as \$\$\n {2}select better_supabase\.can\(can_reach\.scope, can_reach\.scope_id, can_reach\.permission\)\n\$\$;/,
    );
    expect(sql).not.toContain("authz.reachable_");
  });

  it("also counts the tenants the provider's idsReaching names", () => {
    const sql = provider(reaching);

    expect(sql).toContain(
      "and can_reach.scope_id::text in (select t.id::text from authz.reachable_organization(can_reach.permission) as t(id)))",
    );
    expect(sql).toContain(
      "and not better_supabase.tenant_disabled(can_reach.scope_id)",
    );
    expect(sql).toContain(
      "and better_supabase.cap_allows(can_reach.permission)",
    );
  });

  it("is callable by signed-in users and the service role", () => {
    expect(provider()).toContain(
      "grant execute on function better_supabase.can_reach(text, uuid, text) to anon, authenticated, service_role;",
    );
  });

  it("answers as can() under the roles model", () => {
    const sql = moduleBody("permissions", { modules: { permissions: {} } })!;

    expect(sql).toMatch(
      /function better_supabase\.can_reach[\s\S]*?select better_supabase\.can\(can_reach\.scope, can_reach\.scope_id, can_reach\.permission\)\n\$\$;/,
    );
  });
});
