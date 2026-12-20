import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { BlockSqlAccessProvider } from "../../../src/sql/module-types.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import {
  callerOnlyProvider,
  moduleProvider,
} from "../../fixtures/authorization-provider.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";

const body = (
  modules: AnyBlocksConfig,
  accessProvider: BlockSqlAccessProvider = callerOnlyProvider,
) => moduleBody("invitations", { modules, accessProvider })!;

/** `body` with the tables of `blocks` already in the app's schema. */
const overApp = (
  modules: AnyBlocksConfig,
  blocks: readonly string[],
  accessProvider: BlockSqlAccessProvider = callerOnlyProvider,
) =>
  moduleBody("invitations", {
    modules,
    accessProvider,
    ownTables: ownTablesOf(modules, blocks),
  })!;

describe("invitations module", () => {
  it("keeps the 0.4 table and create_invitation signature", () => {
    const sql = body({});

    expect(sql).toContain('create table "better_supabase"."invitations" (');
    expect(sql).toContain('"declined_at" timestamptz,');
    expect(sql).toContain('"tenant_id" uuid not null,');
    expect(sql).not.toContain(
      'alter table "better_supabase"."invitations" add column "declined_at" timestamptz;',
    );
    expect(sql).not.toContain(
      'alter table "better_supabase"."invitations" alter column "tenant_id" set not null;',
    );
    expect(sql).not.toContain('"prefill" jsonb');
    expect(sql).not.toContain("platform_invitations");
    expect(sql).toContain("valid_for > '30 days'::interval");
    expect(sql).toContain(
      `select "better_supabase"."invite_member"($1, $2, $3, $4) ->> 'token'`,
    );
    expect(sql).toContain(
      "check (\"role\" in ('owner', 'admin', 'member', 'viewer'))",
    );
    expect(sql).toContain("hint = 'INVITATION_INVITER_REVOKED'");
    expect(sql).toContain(
      'grant execute on function "better_supabase"."invitation_preview"(text) to anon, authenticated, service_role;',
    );
  });

  it("runs over the large app's organization_invitations with plain tokens and system invites", () => {
    const sql = overApp(
      {
        permissions: {
          model: "catalog",
          tables: { platformAssignments: "public.user_roles" },
        },
        invitations: {
          tables: {
            invitations: "public.organization_invitations",
            platformInvitations: "public.organization_invitations",
          },
          columns: {
            invitations: {
              tenant: "tenant_id",
              role: "role_id",
              tokenHash: "token",
              acceptedBy: null,
              revokedAt: null,
            },
          },
          options: { tokenStorage: "plain", requireConfirmedEmail: false },
        },
      },
      ["invitations"],
    );

    expect(sql).not.toContain('create table if not exists "public"');
    expect(sql).not.toContain('"better_supabase"."invitations"');
    expect(sql).not.toContain("extensions.digest(token");
    expect(sql).not.toContain("create policy bsb_platform_invitations_read");
    expect(sql).toContain(
      `create policy bsb_invitations_read on "public"."organization_invitations"
  for select to authenticated
  using ("tenant_id" = any(array(select "better_supabase"."invitation_tenant_ids"())) or (select "better_supabase"."platform_invitations_readable"()));`,
    );
    expect(sql).toContain(
      "using errcode = '23505', hint = 'INVITATION_ALREADY_MEMBER'",
    );
    expect(sql).toContain(
      'insert into "public"."user_roles" ("user_id", "role_id")',
    );
    expect(sql).toContain(
      'delete from "public"."organization_invitations" i where i."id" = invitation_id',
    );
    expect(sql).not.toContain("email_confirmed_at is not null");
    expect(sql).toContain(
      `where i."token" = token and i."tenant_id" is null\n  for update;`,
    );
    expect(sql).toContain(
      `where i."token" = token and i."tenant_id" is not null\n  for update;`,
    );
    expect(sql).toMatch(
      /insert into "public"\."organization_invitations" \("email", "role_id", "token", "invited_by", "expires_at", "prefill"\)\n {4}values \(lower\(btrim\(invitee_email\)\), \(select r\.[^\n]*limit 1\), token, auth\.uid\(\), now\(\) \+ valid_for, coalesce\(prefill, '\{\}'\)\)/,
    );
  });

  it("indexes invited_by once when both kinds share a table", () => {
    const sql = overApp(
      {
        permissions: {
          model: "catalog",
          tables: { platformAssignments: "public.user_roles" },
        },
        invitations: {
          tables: {
            invitations: "public.organization_invitations",
            platformInvitations: "public.organization_invitations",
          },
          columns: { invitations: { tenant: "tenant_id" } },
        },
      },
      ["invitations"],
    );

    expect(sql).toContain(
      'create index if not exists invitations_invited_by_idx on "public"."organization_invitations" ("invited_by");',
    );
    expect(sql).not.toMatch(
      /create index[^;]*platform_invitations_invited_by_idx/,
    );
    expect(sql).toContain(
      "-- public.organization_invitations already gets the same index as invitations_invited_by_idx, so this block adds no platform_invitations_invited_by_idx.",
    );
  });

  it("keeps one open platform invitation per email apart from tenant invitations in a shared table", () => {
    const sql = overApp(
      {
        permissions: {
          model: "catalog",
          tables: { platformAssignments: "public.user_roles" },
        },
        invitations: {
          tables: {
            invitations: "public.organization_invitations",
            platformInvitations: "public.organization_invitations",
          },
          columns: { invitations: { tenant: "tenant_id" } },
        },
      },
      ["invitations"],
    );

    expect(sql).not.toContain(
      `drop index if exists "public".platform_invitations_open_email_idx;
create unique index invitations_platform_open_email_idx
  on "public"."organization_invitations" (lower("email")) where "accepted_at" is null and "declined_at" is null and "revoked_at" is null and "tenant_id" is null;`,
    );
    expect(sql).not.toContain(
      "create unique index platform_invitations_open_email_idx",
    );
    expect(sql).toContain(
      'on "public"."organization_invitations" ("tenant_id", lower("email"))',
    );

    const separate = body({ permissions: { model: "catalog" } });

    expect(separate).toContain(
      `create unique index platform_invitations_open_email_idx
  on "better_supabase"."platform_invitations" (lower("email")) where "accepted_at" is null and "declined_at" is null and "revoked_at" is null;`,
    );
    expect(separate).not.toContain("invitations_platform_open_email_idx");
  });

  it("keeps platform invitations in their own table, under a role ceiling", () => {
    const sql = body({
      permissions: { model: "catalog" },
      invitations: { options: { prefill: true, maxValidFor: "14 days" } },
    });

    expect(sql).toContain(
      'create table "better_supabase"."platform_invitations" (',
    );
    expect(sql).toContain(
      "better_supabase.platform_can_assign(auth.uid(), ((select r.",
    );
    expect(sql).toContain(
      'better_supabase.platform_can_assign(pinvite."invited_by", pinvite."role"::text)',
    );
    expect(sql).toContain(
      'better_supabase.can_assign_as(invite."invited_by", invite."tenant_id", invite."role"::text)',
    );
    expect(sql).toContain('"prefill" jsonb not null');
    expect(sql).toContain("valid_for > '14 days'::interval");
  });

  it("rejects unknown roles from the access contract in custom mode", () => {
    const sql = body({
      permissions: {
        model: "custom",
        roles: { owner: [], admin: [], member: [] },
      },
    });

    expect(sql).toContain(
      "not (invitee_role = any (array['owner', 'admin', 'member']::text[]))",
    );
    expect(sql).not.toContain("'viewer'");
  });

  it("lets the provider model accept tenant custom roles", () => {
    const sql = body({ permissions: { model: "provider" } });

    expect(sql).toContain("if invitee_role is not null and false then");
    expect(sql).not.toContain(
      "not (invitee_role = any (array['owner', 'admin', 'member', 'viewer']::text[]))",
    );
  });

  it("rejects removed and invalid options", () => {
    const options = (value: Record<string, unknown>) => () =>
      body({ invitations: { options: value } });

    expect(options({ errorCodes: { NOPE: "P0001" } })).toThrow(/errorCodes/);
    expect(options({ tokenStorage: "md5" })).toThrow(/tokenStorage/);
  });

  it("skips the inviter re-check when the provider answers for the caller only", () => {
    const accept = (modules: AnyBlocksConfig) =>
      renderBlocks(["permissions", "invitations"], {
        modules,
        accessProvider: callerOnlyProvider,
      })
        .map((file) => file.contents)
        .join("\n");

    expect(accept({})).toContain("better_supabase.can_user(invite.");

    const callerOnly = accept({ permissions: { model: "provider" } });

    expect(callerOnly).not.toContain("better_supabase.can_user(invite.");
    expect(callerOnly).toContain(
      "-- The provider model answers for the caller only, so the inviter's",
    );
  });
});

describe("platform invitations under the provider model", () => {
  const PROVIDER: AnyBlocksConfig = { permissions: { model: "provider" } };

  const roles = {
    table: "public.user_roles",
    user: "user_id",
    role: "role_id",
  };

  it("assigns the app's platform role table on accept", () => {
    const sql = body({
      ...PROVIDER,
      invitations: {
        options: {
          platformRoles: {
            ...roles,
            through: { table: "public.app_roles", id: "id", column: "key" },
            canAssign: "authz.can_grant({user}, {role})",
          },
        },
      },
    });

    expect(sql).toContain(
      'create table "better_supabase"."platform_invitations"',
    );
    expect(sql).toContain(
      'insert into "public"."user_roles" ("user_id", "role_id")',
    );
    expect(sql).toContain(
      `coalesce((authz.can_grant(auth.uid(), (select r."key"::text from "public"."app_roles" r`,
    );
    expect(sql).toContain("better_supabase.is_platform('platform.invite')");
    expect(sql).not.toContain("platform_can_assign");
  });

  it("checks the inviter at accept with canAssignFor when canAssign reads the caller", () => {
    const forUser = {
      ...PROVIDER,
      permissions: { model: "provider" as const },
    };

    const sql = (platformRoles: Record<string, unknown>) =>
      body(
        { ...forUser, invitations: { options: { platformRoles } } },
        moduleProvider,
      );

    const callerOnly = sql({ ...roles, canAssign: "authz.can_grant({role})" });

    expect(callerOnly).toContain(
      "coalesce((authz.can_grant(((invitee_role))::text)), false)",
    );
    expect(callerOnly).toContain("better_supabase.platform_can(pinvite.");
    expect(callerOnly).not.toMatch(/can_grant\([^;]*pinvite/);

    const withFor = sql({
      ...roles,
      canAssign: "authz.can_grant({role})",
      canAssignFor: "authz.can_grant_for({user}, {role})",
    });

    expect(withFor).toContain(
      'and coalesce((authz.can_grant_for(pinvite."invited_by", (pinvite."role")::text)), false)',
    );
    expect(() =>
      sql({ ...roles, canAssignFor: "authz.can_grant({role})" }),
    ).toThrow(/canAssignFor/);
    expect(body({ ...forUser }, moduleProvider)).toContain(
      'create or replace function "better_supabase"."accept_invitation_by_id"(invitation_id uuid)',
    );
    expect(body({ ...forUser }, moduleProvider)).toContain(
      'create or replace function "better_supabase"."decline_invitation_by_id"(invitation_id uuid)',
    );
  });

  it("resolves platform roles only among the roles through.where names", () => {
    const through = { table: "public.roles", id: "id", column: "key" };

    const sql = (where?: string, tenantWhere?: string) =>
      overApp(
        {
          ...PROVIDER,
          memberships: {
            tables: { memberships: "public.team_members" },
            columns: { memberships: { role: "role_id" } },
            options: {
              roleThrough:
                tenantWhere === undefined
                  ? through
                  : { ...through, where: tenantWhere },
            },
          },
          invitations: {
            options: {
              platformRoles: {
                ...roles,
                through: where === undefined ? through : { ...through, where },
              },
            },
          },
        },
        ["memberships"],
      );

    const tenantScope = "{row}.scope = 'organization'";

    expect(() => sql(undefined, tenantScope)).toThrow(
      /platformRoles\.through\.where/,
    );
    expect(() => sql("scope = 'system'", tenantScope)).toThrow(
      /where\?: "<condition on \{row\}>"/,
    );

    const scoped = sql("{row}.scope = 'system'", tenantScope);

    expect(scoped).toContain(
      `(select r."id" from "public"."roles" r where (r."id" = better_supabase.try_column_type((invitee_role)::text, (null::"public"."roles")."id") or r."key"::text = (invitee_role)::text) and (r.scope = 'system') order by`,
    );
    expect(scoped).toMatch(
      /if \(select r\."id" from "public"\."roles" r where \(r\."id" = better_supabase\.try_column_type\(\(pinvite\."role"\)::text, \(null::"public"\."roles"\)\."id"\)[^\n]* is null then\n\s*raise exception 'Unknown platform role %'/,
    );
  });

  it("resolves tenant roles only among the roles roleThrough.where names", () => {
    const through = { table: "public.roles", id: "id", column: "key" };

    const modules = (tenantWhere?: string): AnyBlocksConfig => ({
      ...PROVIDER,
      memberships: {
        tables: { memberships: "public.team_members" },
        columns: { memberships: { role: "role_id" } },
        options: {
          roleThrough:
            tenantWhere === undefined
              ? through
              : { ...through, where: tenantWhere },
        },
      },
      organizations: {},
      invitations: {
        options: {
          platformRoles: {
            ...roles,
            through: { ...through, where: "{row}.scope = 'system'" },
          },
        },
      },
    });

    const overMemberships = (config: AnyBlocksConfig) =>
      overApp(config, ["memberships"]);

    expect(() => overMemberships(modules())).toThrow(
      /roleThrough\.where: "public"\."roles" also holds the platform roles/,
    );
    expect(() => overMemberships(modules("scope = 'organization'"))).toThrow(
      /where\?: "<condition on \{row\}>"/,
    );

    const scoped = modules("{row}.scope = 'organization'");
    const tenantOnly = `or r."key"::text = (invitee_role)::text) and (r.scope = 'organization') order by`;

    expect(overMemberships(scoped)).toContain(tenantOnly);
    expect(overMemberships(scoped)).toMatch(
      /if \(select r\."id" from "public"\."roles" r where \(r\."id" = better_supabase\.try_column_type\(\(invite\."role"\)::text, \(null::"public"\."roles"\)\."id"\) or r\."key"::text = \(invite\."role"\)::text\) and \(r\.scope = 'organization'\)[^\n]* is null then\n\s*raise exception 'Unknown role %'/,
    );
    expect(
      moduleBody("organizations", {
        modules: scoped,
        ownTables: ownTablesOf(scoped, ["memberships"]),
      }),
    ).toContain(
      `or r."key"::text = (role)::text) and (r.scope = 'organization')`,
    );
    expect(
      overMemberships({
        ...scoped,
        invitations: { options: { platformRoles: roles } },
      }),
    ).toContain(tenantOnly);
  });

  it("checks every write to the roles tables against where with bsb_role_scope", () => {
    const through = { table: "public.roles", id: "id", column: "key" };

    const modules = (where: boolean): AnyBlocksConfig => ({
      ...PROVIDER,
      memberships: {
        tables: { memberships: "public.team_members" },
        columns: { memberships: { role: "role_id" } },
        options: {
          roleThrough: where
            ? { ...through, where: "{row}.scope = 'organization'" }
            : through,
        },
      },
      invitations: {
        options: {
          platformRoles: {
            ...roles,
            through: where
              ? {
                  ...through,
                  table: "public.platform_roles",
                  where: "{row}.scope = 'system'",
                }
              : { ...through, table: "public.platform_roles" },
          },
        },
      },
    });

    const memberships = (config: AnyBlocksConfig) =>
      moduleBody("memberships", {
        modules: config,
        ownTables: ownTablesOf(config, ["memberships"]),
      })!;

    const tenant = memberships(modules(true));

    expect(tenant).toContain(
      `where r."id"::text = new."role_id"::text and (r.scope = 'organization')`,
    );
    expect(tenant).toContain("hint = 'MEMBERSHIP_ROLE_SCOPE'");
    expect(tenant).toContain(
      `create trigger "bsb_role_scope" before insert or update of "role_id" on "public"."team_members"`,
    );

    const platform = overApp(modules(true), ["memberships"]);

    expect(platform).toContain(
      `where r."id" = better_supabase.try_column_type(new."role_id"::text, (null::"public"."platform_roles")."id") and (r.scope = 'system')`,
    );
    expect(platform).toContain("hint = 'PLATFORM_ROLE_SCOPE'");
    expect(platform).toContain(
      `create trigger "bsb_role_scope" before insert or update of "role_id" on "public"."user_roles"`,
    );

    const unscoped = memberships(modules(false));

    expect(unscoped).not.toContain('create trigger "bsb_role_scope"');

    const unscopedPlatform = overApp(modules(false), ["memberships"]);

    expect(unscopedPlatform).not.toContain("PLATFORM_ROLE_SCOPE");
    expect(moduleBody("memberships", { modules: {} })).not.toContain(
      "bsb_role_scope",
    );
  });

  it("refuses platform invitations without platformRoles and checks its shape", () => {
    expect(body(PROVIDER)).toContain("INVITATION_SCOPE_UNSUPPORTED");

    const plain = body({
      ...PROVIDER,
      invitations: { options: { platformRoles: roles } },
    });

    expect(plain).toContain(
      "No platform role ceiling: holding the invite permission is enough.",
    );
    expect(() =>
      body({
        ...PROVIDER,
        invitations: { options: { platformRoles: "public.user_roles" } },
      }),
    ).toThrow(/platformRoles must be/);
    expect(() =>
      body({
        ...PROVIDER,
        invitations: {
          options: { platformRoles: { ...roles, through: { table: "x" } } },
        },
      }),
    ).toThrow(/through must be/);
    expect(() =>
      body({
        ...PROVIDER,
        invitations: {
          options: { platformRoles: { ...roles, table: "user_roles" } },
        },
      }),
    ).toThrow(/must be "schema.table"/);
  });
});

describe("update_invitation", () => {
  it("edits an open invitation with the invite checks and keeps the token", () => {
    const sql = body({ invitations: { options: { prefill: true } } });

    expect(sql).toContain(
      'create or replace function "better_supabase"."update_invitation"(\n  invitation_id uuid,\n  invitee_email text default null,\n  invitee_role text default null,\n  prefill jsonb default null\n)',
    );
    expect(sql).toContain(
      'grant execute on function "better_supabase"."update_invitation"(uuid, text, text, jsonb) to authenticated, service_role;',
    );
    expect(sql).toContain('updated."prefill" := prefill;');

    const fn = sql.slice(sql.indexOf('"update_invitation"('));

    expect(fn.slice(0, fn.indexOf("$$;"))).not.toContain("token_hash");
    expect(body({})).not.toContain('updated."prefill" := prefill;');
  });

  it("refuses an expired invitation", () => {
    const fn = body({}).slice(body({}).indexOf('"update_invitation"('));

    expect(fn).toMatch(
      /if current_invite\."expires_at" < now\(\) then\n\s*raise exception 'The invitation has expired; resend it to renew it' using errcode = '[0-9A-Z]{5}', hint = 'INVITATION_EXPIRED';/,
    );
    expect(fn).not.toMatch(/expired[^\n]*\n[^\n]*INVITATION_INVALID/);

    const accept = body({}).slice(body({}).indexOf('"accept_invitation"('));

    expect(accept).toMatch(
      /if invite\."expires_at" < now\(\) then\n\s*raise exception 'The invitation has expired; ask for a new one' using errcode = 'P0002', hint = 'INVITATION_EXPIRED';/,
    );
  });
});

describe("invitation_preview_extra", () => {
  it("merges the app's keys into the preview when the hook exists", () => {
    const sql = body({
      invitations: {
        hooks: { functions: { invitation_preview_extra: "app.preview" } },
      },
    });

    expect(sql).toContain(`to_regprocedure('"app"."preview"(uuid)')`);
    expect(sql).toContain(
      'preview := preview || "better_supabase"."invitation_extra"(invitation);',
    );
  });

  it("returns the hook's keys and the inviter's profile with every invitation", () => {
    const sql = body({});

    expect(sql).toContain(
      'revoke execute on function "better_supabase"."invitation_extra"(uuid) from public, anon, authenticated;',
    );
    expect(sql).not.toMatch(
      /grant execute on function "better_supabase"\."invitation_extra"/,
    );

    for (const row of ["created", "updated"]) {
      expect(sql).toContain(
        `) || "better_supabase"."invitation_extra"(${row}."id"))`,
      );
    }

    expect(sql).not.toContain("'inviter'");

    const withProfiles = renderBlocks(["profiles", "invitations"], {}).find(
      (file) => file.module === "invitations" && file.kind === "schema",
    )!.contents;

    expect(withProfiles).toContain(
      `'inviter', (select jsonb_build_object('id', pr."id", 'username', pr."username", 'fullName', pr."full_name"`,
    );
    expect(withProfiles).toContain(
      `from "better_supabase"."profiles" pr where pr."id" = created."invited_by")`,
    );
  });

  it("checks revoke and read with the invite key unless they are set", () => {
    const renamed = body({
      invitations: { permissions: { invite: "member.invite" } },
    });

    expect(renamed).toContain("'member.invite'");
    expect(renamed).not.toContain("'members.invite'");

    const own = body({
      invitations: {
        permissions: {
          invite: "member.invite",
          revoke: "member.revoke",
          read: "member.view",
        },
      },
    });

    expect(own).toContain("tenant_ids_with('member.view')");

    const listing = renderBlocks(["organizations", "invitations"], {
      modules: { invitations: { permissions: { invite: "member.invite" } } },
      accessProvider: moduleProvider,
    })
      .map((file) => file.contents)
      .join("\n");

    expect(listing).not.toContain("'members.invite'");
    expect(own).toContain("'member.revoke'");
  });
});

describe("an inviter whose account is deleted", () => {
  it("revokes their open invitations when the foreign key clears invited_by", () => {
    const sql = body({});

    expect(sql).toContain(
      `if new."accepted_at" is null and new."declined_at" is null and new."revoked_at" is null then
    new."revoked_at" := now();`,
    );
    expect(sql).toContain(
      `create trigger "bsb_invitation_inviter_removed" before update of "invited_by" on "better_supabase"."invitations"
  for each row when (old."invited_by" is not null and new."invited_by" is null)`,
    );
  });

  it("expires them when revokedAt is mapped to null", () => {
    const sql = body({
      invitations: { columns: { invitations: { revokedAt: null } } },
    });

    expect(sql).toContain(
      `new."expires_at" := least(new."expires_at", now());`,
    );
  });

  it("guards the app's own table too, and adds nothing without an inviter column", () => {
    expect(
      overApp({ invitations: { tables: { invitations: "public.invites" } } }, [
        "invitations",
      ]),
    ).toContain(
      `create trigger "bsb_invitation_inviter_removed" before update of "invited_by" on "public"."invites"`,
    );
    expect(
      body({ invitations: { columns: { invitations: { invitedBy: null } } } }),
    ).not.toContain("inviter_removed");
  });
});
