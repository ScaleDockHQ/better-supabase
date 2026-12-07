import { describe, expect, it } from "vitest";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

describe("partners module", () => {
  it("assigns a tenant through a platform permission and refuses a nested act", () => {
    const sql = moduleBody("partners", { modules: { partners: {} } });

    expect(sql).toContain("assign_tenant_partner");
    expect(sql).toContain("partner_can");
    expect(sql).toContain("better_supabase.interactive_session()");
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
    expect(withKind).toContain("partner.user.impersonate");
    expect(withKind).toContain("add_partner_member");
    expect(withKind).toContain("partner_tenants");
    expect(withKind).toContain("create_partner_tenant");
  });

  it("refuses other partners' staff unless excludeTargets replaces the default", () => {
    const kinds = {
      authorize: ["app.reseller_support_authorizer"],
      kinds: { reseller_support: { scoped: true } },
    };

    const implied = renderBlocks(["impersonation", "partners"], {
      modules: { partners: {}, impersonation: { options: kinds } },
    })
      .map((file) => file.contents)
      .join("\n");

    const replaced = renderBlocks(["impersonation", "partners"], {
      modules: {
        partners: {},
        impersonation: { options: { ...kinds, excludeTargets: [] } },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(implied).toContain("better_supabase.is_partner_member(target)");
    expect(replaced).not.toContain("better_supabase.is_partner_member(target)");
  });

  it("reads a billing plan only when subscriptions live in billing_subscriptions", () => {
    const sync = renderBlocks(["partners", "billing"], {
      modules: { partners: {}, billing: {} },
    })
      .map((file) => file.contents)
      .join("\n");

    const webhook = renderBlocks(["partners", "billing"], {
      modules: {
        partners: {},
        billing: { options: { subscriptions: "webhook" } },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(sync).not.toContain("billing_subscriptions");
    expect(webhook).toContain('"better_supabase"."billing_subscriptions"');
  });

  it("denies a kind's permission keys for reads as well as writes", () => {
    const sql = renderBlocks(["impersonation"], {
      modules: {
        impersonation: {
          options: {
            authorize: ["app.reseller_support_authorizer"],
            kinds: {
              reseller_support: {
                scoped: true,
                deny: {
                  permissions: [
                    "billing.manage",
                    "organization.delete",
                    "apiKey.create",
                    "dataExport.create",
                    "auditLog.reveal",
                  ],
                },
              },
            },
          },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("support_kind_allows_permission");
    expect(sql).toContain("billing.manage");
    expect(sql).toContain("auditLog.reveal");
    expect(sql).toContain("support_session_live");
    expect(sql).toContain("grant_ref");
  });
});
