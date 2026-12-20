import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";
import { moduleBody, renderBlocks } from "../app-columns.ts";

const LARGE_APP: AnyBlocksConfig = {
  permissions: { model: "catalog", platformClaim: "system_permissions" },
  memberships: {
    tables: { memberships: "public.organization_users" },
    columns: {
      memberships: {
        tenant: "organization_id",
        role: "role_id",
        lastUsedAt: null,
      },
    },
  },
  organizations: {
    tables: { organizations: "public.organizations" },
    columns: { organizations: { createdBy: null, deletedAt: null } },
    permissions: { removeMember: "organization.members.remove" },
    hooks: {
      schema: "public",
      functions: { after_organization_create: "seed_organization" },
    },
    options: {
      attributes: ["website", "default_currency"],
      reservedSlugs: ["app"],
    },
  },
};

const LARGE_APP_TABLES = ownTablesOf(LARGE_APP, [
  "memberships",
  "organizations",
]);

const body = (
  modules: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>> = {},
) =>
  moduleBody("organizations", {
    modules,
    ownTables,
    accessProvider: moduleProvider,
  })!;

describe("organizations module", () => {
  it("lists the caller's organizations, members and invitations", () => {
    const sql = renderBlocks(["organizations", "invitations"], {
      modules: { invitations: {} },
    }).find((file) => file.module === "organizations")!.contents;

    expect(sql).toContain(
      'function "better_supabase"."list_my_organizations"()',
    );
    expect(sql).toContain('function "better_supabase"."list_members"');
    expect(sql).toContain(
      'function "better_supabase"."list_organization_invitations"',
    );
    expect(body({})).not.toContain("list_organization_invitations");
  });

  it("resolves role keys among the tenant's own roles with a mapped roles.tenant", () => {
    const modules: AnyBlocksConfig = {
      permissions: {
        model: "catalog",
        tables: { roles: "public.roles" },
        columns: { roles: { tenant: "organization_id", scope: null } },
      },
    };

    const sql = body(modules, ownTablesOf(modules, ["permissions"]));

    expect(sql).toContain(
      `(select r."id" from "public"."roles" r where (r."id" = better_supabase.try_column_type((role)::text, (null::"public"."roles")."id") or r."key" = (role)::text) and (r."organization_id" = organization or r."organization_id" is null) order by coalesce(r."id" = better_supabase.try_column_type((role)::text, (null::"public"."roles")."id"), false) desc, (r."organization_id" is not null) desc limit 1)`,
    );
    expect(body({ permissions: { model: "catalog" } })).not.toContain(
      "is not null) desc limit 1",
    );
  });

  it("checks members.read in list_members unless permissions remap listMembers", () => {
    expect(body({})).toContain(
      "member_can((select auth.uid()), organization, 'members.read'), false) then\n    raise exception 'Not allowed to list members'",
    );
    expect(
      body({
        organizations: {
          permissions: { listMembers: "organization.members.view" },
        },
      }),
    ).toContain(
      "member_can((select auth.uid()), organization, 'organization.members.view'), false)",
    );
  });

  it("lets platform keys change roles and remove members", () => {
    const sql = body({
      organizations: {
        permissions: {
          updateRolePlatform: "platform.members.update_role",
          removeMemberPlatform: "platform.members.remove",
        },
      },
    });

    expect(sql).toContain(
      "and not (select coalesce(better_supabase.is_platform('platform.members.update_role'), false)) then\n    raise exception 'Not allowed to change roles'",
    );
    expect(sql).toContain(
      "and not (select coalesce(better_supabase.is_platform('platform.members.remove'), false)) then\n    raise exception 'Not allowed to remove members'",
    );
  });

  it("audits under the shared categories", () => {
    const audited = (options: Record<string, unknown>) =>
      renderBlocks(["organizations", "audit"], {
        modules: { organizations: { options } },
      }).find(
        (file) => file.module === "organizations" && file.kind === "schema",
      )!.contents;

    expect(audited({})).toContain(
      "event_type => 'organization.deleted',\n    category => 'configuration',",
    );
    expect(audited({})).toContain("category => 'membership',");

    const optedOut = renderBlocks(["organizations", "audit"], {
      modules: { organizations: { audit: false } },
    }).find(
      (file) => file.module === "organizations" && file.kind === "schema",
    )!.contents;

    expect(optedOut).not.toContain("audit_event(");
  });

  it("deletes through data-lifecycle or not at all with deleteMode", () => {
    const lifecycle = renderBlocks(["organizations", "data-lifecycle"], {
      modules: { organizations: { options: { deleteMode: "lifecycle" } } },
    }).find(
      (file) => file.module === "organizations" && file.kind === "schema",
    )!.contents;

    expect(lifecycle).toContain(
      'perform "better_supabase"."request_organization_deletion"(organization);',
    );

    const none = body({ organizations: { options: { deleteMode: "none" } } });

    expect(none).not.toContain(
      'create or replace function "better_supabase"."delete_organization"',
    );
    expect(() =>
      body({ organizations: { options: { deleteMode: "lifecycle" } } }),
    ).toThrow(/needs the data-lifecycle module/);
    expect(() =>
      body({ organizations: { options: { deleteMode: "archive" } } }),
    ).toThrow(/must be "hard", "soft", "lifecycle" or "none"/);
  });

  it("transfers ownership in one update and refuses a disabled new owner", () => {
    const sql = body({});

    expect(sql).toContain(
      "if better_supabase.user_disabled(new_owner) then\n    raise exception 'The new owner is disabled'",
    );
    expect(sql).toContain(
      `update "better_supabase"."memberships" m set "role" = case\n      when m."user_id" = new_owner then 'owner'\n      else former_role\n    end`,
    );
  });

  it("checks the own-role rule and both roles' ceilings in update_member_role", () => {
    const sql = body({});

    expect(sql).toContain(
      "if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(member = auth.uid(), false) then",
    );
    expect(sql).toContain(
      "if not better_supabase.can_assign(organization, previous_assignable)\n    or not better_supabase.can_assign(organization, (role)::text) then",
    );
  });

  it("owns its table and makes the creator the owner", () => {
    const sql = body({});

    expect(sql).toContain('create table "better_supabase"."organizations" (');
    expect(sql).toContain(
      'insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")\n  values (organization, owner, \'owner\');',
    );
    expect(sql).toContain(
      'create constraint trigger "bsb_organization_owner" after update of "role", "organization_id", "disabled_at" or delete',
    );
    expect(sql).toMatch(
      /perform 1 from "better_supabase"\."organizations" o .* for update;/,
    );
    expect(sql).toContain('"slug" text not null');
    expect(sql).toContain("coalesce(attrs ->> 'slug', '')");
    expect(sql).toContain("memberships_organization_fkey");
    expect(sql).toContain("on delete cascade;");
    expect(sql).toContain("deferrable initially deferred");
    expect(sql).toContain("hint = 'ORGANIZATION_ROLE_CEILING'");
    expect(sql).not.toContain("better_supabase.trusted");
    expect(sql).toContain(
      "  if not (current_user in ('anon', 'authenticated')) then\n    return new;",
    );
    expect(sql).toMatch(
      /create or replace function "better_supabase"\."guard_membership"\(\)\nreturns trigger\nlanguage plpgsql\nset search_path/,
    );
    expect(sql).toContain(
      'delete from "better_supabase"."organizations" where "id" = organization;',
    );
  });

  it("runs over the large app's tables with catalog role ids and its seeding hook", () => {
    const sql = renderBlocks(["organizations"], {
      modules: LARGE_APP,
      ownTables: LARGE_APP_TABLES,
      accessProvider: moduleProvider,
    }).find((file) => file.module === "organizations")!.contents;

    expect(sql).not.toContain(
      'create table if not exists "public"."organizations"',
    );
    expect(sql).toContain(
      `'insert into "public"."organizations" ("name", "slug"%s) select r."name", r."slug"%s from`,
    );
    expect(sql).toContain(
      "from unnest(array['website', 'default_currency']) c\n  where attrs ? c;",
    );
    expect(sql).toContain(
      'select r."id" from "better_supabase"."roles" r where (r."id" = better_supabase.try_column_type((\'owner\')::text, (null::"better_supabase"."roles")."id")',
    );
    expect(sql).toContain(
      `to_regprocedure('"public"."seed_organization"(uuid, uuid)')`,
    );
    expect(sql).toContain("'organization.members.remove'");
    expect(sql).toContain(`lower(value) = any (array['app']::text[])`);
    expect(sql).toContain('o."disabled_at" is null');
    expect(sql).toContain('on "public"."organization_users"');
  });

  it("soft-deletes, renders without the owner guard and checks its options", () => {
    const soft = body({
      organizations: { options: { deleteMode: "soft", ownerInvariant: false } },
    });

    expect(soft).toContain('set "deleted_at" = now()');
    expect(soft).not.toContain("bsb_organization_owner");
    expect(soft).toContain("guard_membership");
    expect(() =>
      body({ organizations: { options: { assignmentCeiling: false } } }),
    ).toThrow(/assignmentCeiling/);
    expect(() =>
      body({
        organizations: {
          options: { deleteMode: "soft" },
          columns: { organizations: { deletedAt: null } },
        },
      }),
    ).toThrow(/deleteMode 'soft' needs the deletedAt column/);
    expect(() =>
      body({ organizations: { options: { attributes: ["x; drop"] } } }),
    ).toThrow(/is not a valid column/);
  });

  it("adds extra columns, copies them on writes and returns them from mine", () => {
    const sql = body({
      organizations: {
        options: { extraColumns: { plan: "text not null default 'free'" } },
      },
    });

    expect(sql).toContain(
      `alter table "better_supabase"."organizations" add column "plan" text not null default 'free';`,
    );
    expect(sql).toContain(`from unnest(array['plan']) c`);
    expect(sql).toContain(
      `"plan" = case when attrs ? 'plan' then r."plan" else o."plan" end`,
    );
    expect(sql).toMatch(/role text,[^)]*attributes jsonb\s+\)/);
    expect(sql).toContain(`jsonb_build_object('plan', o."plan")`);
    expect(body({})).not.toContain("attributes jsonb");
  });

  it("leaves out the columns attributesExclude names", () => {
    const sql = body({
      organizations: {
        options: {
          extraColumns: { plan: "text", secret: "text" },
          attributesExclude: ["secret"],
        },
      },
    });

    expect(sql).toContain(`jsonb_build_object('plan', o."plan")`);
    expect(sql).not.toContain(`'secret'`);
    expect(() =>
      body({
        organizations: {
          options: { attributes: ["secret"], attributesExclude: ["secret"] },
        },
      }),
    ).toThrow(/both attributes and attributesExclude/);
  });

  it("returns the app's attribute columns from mine", () => {
    const sql = body(LARGE_APP, LARGE_APP_TABLES);

    expect(sql).toContain(
      `jsonb_build_object('website', o."website", 'default_currency', o."default_currency")`,
    );

    for (const column of ["website", "default_currency"]) {
      expect(sql).not.toContain(`add column if not exists "${column}"`);
    }
  });

  it("calls before_organization_update and after_organization_update", () => {
    const sql = body({});

    expect(sql).toContain(
      `to_regprocedure('"public"."before_organization_update"(uuid, jsonb)')`,
    );
    expect(sql).toContain(
      `to_regprocedure('"public"."after_organization_update"(uuid, jsonb)')`,
    );
  });

  it("leaves role checks to an external guard on request", () => {
    const appMemberships: AnyBlocksConfig = {
      memberships: { tables: { memberships: "public.team_members" } },
    };

    const external = body(
      {
        ...appMemberships,
        organizations: { options: { assignmentGuard: "external" } },
      },
      ownTablesOf(appMemberships),
    );

    expect(external).not.toContain(
      'create or replace function "better_supabase"."guard_membership"',
    );
    expect(external).toContain("bsb_organization_owner");
    expect(external).toContain("better_supabase.can_assign(organization,");
    expect(() =>
      body({ organizations: { options: { assignmentGuard: "external" } } }),
    ).toThrow(/must be your own/);
    expect(() =>
      body({ organizations: { options: { assignmentGuard: "none" } } }),
    ).toThrow(/must be "module" or "external"/);
  });

  it("lets platform staff update and delete with their own keys", () => {
    const sql = body({
      organizations: {
        permissions: {
          updatePlatform: "platform.organization.update",
          deletePlatform: "platform.organization.delete",
        },
      },
    });

    expect(sql).toContain(
      "and not (select coalesce(better_supabase.is_platform('platform.organization.update'), false))",
    );
    expect(sql).toContain(
      "and not (select coalesce(better_supabase.is_platform('platform.organization.delete'), false))",
    );
    expect(body({})).not.toContain("platform.organization");
  });

  it("lets platform staff read every organization with readPlatform", () => {
    const sql = body({
      organizations: {
        permissions: { readPlatform: "platform.organization.read" },
      },
    });

    expect(sql).toMatch(
      /better_supabase\.member_organization_ids\(\)\)\) or \(select coalesce\(better_supabase\.is_platform\('platform\.organization\.read'\), false\)\)/,
    );
    expect(body({})).not.toContain("platform.organization.read");
  });

  it("checks a create permission when one is configured", () => {
    expect(
      body({
        organizations: { permissions: { create: "organizations.create" } },
      }),
    ).toContain("better_supabase.is_platform('organizations.create')");
    expect(body({})).not.toContain("Not allowed to create an organization");
  });

  it("installs after tenant and access", () => {
    const names = resolveBlocks(["organizations"]).map((m) => m.name);

    expect(names).toEqual([
      "updated-at",
      "memberships",
      "permissions",
      "organizations",
      "seeds",
    ]);
    expect(
      moduleBody("organizations", {
        modules: { organizations: { mode: "custom" } },
      }),
    ).toBeUndefined();
  });
});

describe("roles through a lookup table", () => {
  const THROUGH: AnyBlocksConfig = {
    permissions: { model: "provider" },
    memberships: {
      tables: { memberships: "public.team_members" },
      columns: { memberships: { tenant: "team_id", role: "role_id" } },
      options: {
        roleThrough: { table: "public.team_roles", id: "id", column: "key" },
      },
    },
  };

  const THROUGH_TABLES = ownTablesOf(THROUGH, ["memberships"]);

  it("stores role ids and checks and assigns by role name", () => {
    const sql = body(THROUGH, THROUGH_TABLES);

    expect(sql).toContain(
      `can_assign(target_tenant, (select r."key"::text from "public"."team_roles" r where r."id"::text = (target_role)::text))`,
    );
    expect(sql).toContain(
      `set "role_id" = (select r."id" from "public"."team_roles" r where (r."id" = better_supabase.try_column_type((role)::text, (null::"public"."team_roles")."id") or r."key"::text = (role)::text)`,
    );
    expect(sql).toContain("hint = 'ORGANIZATION_ROLE_UNKNOWN'");

    const tenant = moduleBody("memberships", {
      modules: THROUGH,
      ownTables: THROUGH_TABLES,
      accessProvider: moduleProvider,
    })!;

    expect(tenant).toContain(
      `jsonb_build_array((select r."key"::text from "public"."team_roles" r where r."id"::text = (m."role_id")::text))`,
    );

    const invitations = moduleBody("invitations", {
      modules: { ...THROUGH, invitations: {} },
      ownTables: THROUGH_TABLES,
      accessProvider: moduleProvider,
    })!;

    expect(invitations).toContain(
      `if (select r."id" from "public"."team_roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"public"."team_roles")."id")`,
    );
    expect(invitations).toContain(
      `can_assign(tenant, (select r."key"::text from "public"."team_roles" r where r."id"::text = (((select r."id" from "public"."team_roles" r where (`,
    );
  });

  it("rejects roleThrough on a managed table or in the wrong shape", () => {
    expect(() =>
      moduleBody("memberships", {
        modules: {
          memberships: {
            options: {
              roleThrough: { table: "public.roles", id: "id", column: "key" },
            },
          },
        },
      }),
    ).toThrow(/describes your own memberships table/);
    expect(() =>
      moduleBody("memberships", {
        modules: { memberships: { options: { roleThrough: "public.roles" } } },
      }),
    ).toThrow(/roleThrough must be/);
  });

  it("takes the role lookup from the provider's role sources", () => {
    const { options: _options, ...tenant } = THROUGH["memberships"]!;

    const layout = {
      modules: { ...THROUGH, memberships: tenant },
      ownTables: THROUGH_TABLES,
      accessProvider: {
        ...moduleProvider,
        roleSources: [
          {
            table: "public.team_members",
            role: {
              column: "role_id",
              through: { table: "public.team_roles", id: "id", column: "key" },
            },
          },
        ],
      },
    };

    expect(moduleBody("memberships", layout)).toContain(
      `from "public"."team_roles" r where r."id"::text = (m."role_id")::text`,
    );
    expect(
      moduleBody("memberships", {
        ...layout,
        modules: {
          ...layout.modules,
          memberships: {
            ...tenant,
            columns: { memberships: { role: "role" } },
          },
        },
      }),
    ).not.toContain("team_roles");
  });

  it("takes the membership disabledAt column from the provider", () => {
    const { options: _options, ...tenant } = THROUGH["memberships"]!;

    const layout = {
      modules: { ...THROUGH, memberships: tenant },
      ownTables: THROUGH_TABLES,
      accessProvider: {
        ...moduleProvider,
        memberships: [
          {
            table: "public.team_members",
            userColumn: "user_id",
            scope: { value: "team" },
            idColumn: "team_id",
            disabledAt: "off_at",
          },
        ],
      },
    };

    expect(moduleBody("memberships", layout)).toContain(`"off_at" is null`);
    expect(
      moduleBody("memberships", {
        ...layout,
        accessProvider: { ...moduleProvider, memberships: [] },
      }),
    ).not.toContain(`"off_at" is null`);
  });

  it("takes platformRoles from the provider unless the config sets it", () => {
    const platform = {
      table: "public.user_roles",
      user: "user_id",
      role: "role_id",
      canAssign: "acme.can_assign_any({role}, null, 'global', null)",
    };

    const layout = {
      modules: { ...THROUGH, invitations: {} },
      ownTables: THROUGH_TABLES,
      accessProvider: { ...moduleProvider, platformRoles: platform },
    };

    expect(moduleBody("invitations", layout)).toContain("acme.can_assign_any(");
    expect(
      moduleBody("invitations", {
        ...layout,
        modules: {
          ...THROUGH,
          invitations: {
            options: {
              platformRoles: { ...platform, canAssign: "mine.can({role})" },
            },
          },
        },
      }),
    ).toContain("mine.can(");
  });

  it("asks another member's sole-owned organizations with the configured key", () => {
    const sql = (options: Record<string, unknown>) =>
      renderBlocks(["organizations"], {
        modules: { organizations: { options } },
      })
        .map((file) => file.contents)
        .join("\n");

    expect(sql({})).toContain(
      `better_supabase.member_can(auth.uid(), m."organization_id", 'members.remove')`,
    );
    expect(sql({ soleOwnedPermission: "person.update" })).toContain(
      `better_supabase.member_can(auth.uid(), m."organization_id", 'person.update')`,
    );
  });
});
