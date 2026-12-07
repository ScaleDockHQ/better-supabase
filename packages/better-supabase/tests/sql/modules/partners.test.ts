import { describe, expect, it } from "vitest";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";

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

  it("reads a configured role, permission and tenant key", () => {
    const keyed = moduleBody("partners", {
      modules: {
        partners: {
          options: {
            tenantKey: "public.tenants.id",
            ownerRole: "partner_lead",
            permissions: { organizationRead: "partner.custom.read" },
          },
        },
        organizations: {
          columns: {
            organizations: { slug: null, createdAt: null, disabledAt: null },
          },
        },
      },
    });

    expect(keyed).toContain('"public"."tenants"');
    expect(keyed).toContain("partner_lead");
    expect(keyed).toContain("partner.custom.read");
    expect(keyed).toContain("null::text");

    const roles = moduleBody("partners", {
      modules: {
        partners: {
          options: { roles: { partner_admin: ["partner.organization.read"] } },
        },
      },
    });

    expect(roles).toContain("partner_admin");
    expect(roles).toContain("partner.organization.read");

    const granted = moduleBody("partners", {
      modules: { partners: {} },
      accessProvider: {
        ...moduleProvider,
        scopes: ["organization", "partner"],
      },
    });

    expect(granted).toContain("authz.can_assign");
    expect(granted).toContain("authz.ids_partner");

    const unassigned = moduleBody("partners", {
      modules: { partners: {} },
      accessProvider: {
        ...moduleProvider,
        scopes: ["partner"],
        functions: { ...moduleProvider.functions, canAssign: "" },
      },
    });

    expect(unassigned).not.toContain("authz.can_assign");
    expect(unassigned).toContain("authz.ids_partner");
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { tenantKey: "tenants" } } },
      }),
    ).toThrow(/schema.table.column/);
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { ownerRole: "Bad" } } },
      }),
    ).toThrow(/ownerRole must be a role name/);
    expect(() =>
      moduleBody("partners", {
        modules: {
          partners: {
            options: { permissions: { organizationRead: "Bad key" } },
          },
        },
      }),
    ).toThrow(/must be a permission key/);
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { roles: [] } } },
      }),
    ).toThrow(/roles must be an object/);
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { roles: { "Bad role": [] } } } },
      }),
    ).toThrow(/must be an array of permission keys/);
    expect(() =>
      moduleBody("partners", {
        modules: {
          partners: { options: { roles: { partner_admin: ["Bad key"] } } },
        },
      }),
    ).toThrow(/permission key that is not a name/);
    expect(() =>
      moduleBody("partners", {
        modules: {
          partners: {},
          impersonation: {
            options: { kinds: { reseller_support: { permission: "Bad key" } } },
          },
        },
      }),
    ).toThrow(/reseller_support.permission must be a permission key/);
  });

  it("covers role assignment, a valid reseller kind and the audit read", () => {
    const assigned = moduleBody("partners", {
      modules: {
        partners: {
          options: { assigns: { partner_admin: ["partner_lead"], vacant: [] } },
        },
        impersonation: {
          options: {
            kinds: {
              reseller_support: {
                permission: "partner.user.impersonate",
                readOnly: true,
                maxTtl: "2 hours",
              },
            },
          },
        },
      },
      authzVersionsProvider: {
        name: "acme",
        function: "acme.version",
        bump: "acme.bump({users})",
      },
    });

    expect(assigned).toContain("partner_admin");
    expect(assigned).toContain("'{}'::text[]");
    expect(assigned).toContain("partner.user.impersonate");
    expect(assigned).toContain("'2 hours'::interval");
    expect(assigned).toContain("acme.bump");

    const audited = renderBlocks(["partners", "audit"], {
      modules: { partners: {}, audit: { columns: { log: { summary: null } } } },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(audited).toContain("partner_audit");
    expect(audited).toContain("null::text");

    const versions = renderBlocks(["partners", "sessions"], {
      modules: { partners: {}, sessions: {} },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(versions).toContain("bump_authz_versions");

    const noPlan = renderBlocks(["partners", "billing"], {
      modules: {
        partners: {},
        billing: {
          options: { subscriptions: "webhook" },
          columns: { subscriptions: { plan: null } },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(noPlan).toContain("null::text as plan");
    expect(() =>
      moduleBody("partners", {
        modules: {
          partners: { options: { assigns: { partner_admin: "nope" } } },
        },
      }),
    ).toThrow(/must be a list of role names/);
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { assigns: { partner_admin: [1] } } } },
      }),
    ).toThrow(/must be a list of role names/);
    expect(() =>
      moduleBody("partners", {
        modules: { partners: { options: { assigns: [] } } },
      }),
    ).toThrow(/assigns must be an object/);
  });
});
