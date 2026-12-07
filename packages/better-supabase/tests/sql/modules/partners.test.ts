import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";

describe("partners module", () => {
  it("assigns a tenant through a platform permission and refuses a nested act", () => {
    const sql = moduleBody("partners", { modules: { partners: {} } });

    expect(sql).toContain("assign_tenant_partner");
    expect(sql).toContain("partner_can");
    expect(sql).toContain("auth.jwt() -> 'act' is not null");
    expect(sql).toContain("PARTNERS_FORBIDDEN");
    expect(sql).toContain("disable_partner");
    expect(sql).toContain("alter table");
    expect(sql).toContain("partner_id");
  });

  it("emits the reseller authorizer only when that kind is configured", () => {
    const plain = moduleBody("partners", { modules: { partners: {} } });

    const withKind = moduleBody("partners", {
      modules: {
        partners: {},
        impersonation: {
          options: { kinds: { reseller_support: { scoped: true } } },
        },
      },
    });

    expect(plain).not.toContain("reseller_support_authorizer");
    expect(withKind).toContain("reseller_support_authorizer");
    expect(withKind).toContain("reseller.user.impersonate");
  });
});
