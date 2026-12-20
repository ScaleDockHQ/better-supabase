import type { BlockSqlContext } from "../context.ts";
import type {
  BlockSqlAccessProvider,
  BlockSqlLayout,
  BlockSqlDefinition,
} from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import {
  supportPermissionOpen,
  supportPlatformOpen,
  supportTenantMatch,
} from "../actor-guard.ts";
import { providerGuestFunctions } from "../guest-sql.ts";
import {
  activeMembership,
  disabledHelpers,
  disabledHelpersNeedLaterTables,
  ensureCheck,
  membershipSuspended,
  schemaPreamble,
} from "../shared.ts";
import { manyRoles, membershipRolesTable } from "./membership-roles.ts";
import { roleNameOf } from "./memberships.ts";
import { signInMatch } from "./mfa-sign-in-policy.ts";
import { catalogRoles } from "./permissions-catalog-roles.ts";
import { catalogAudit, membershipRoleKey } from "./permissions-catalog.ts";
import { capFor, delegationSql } from "./permissions-delegation.ts";
import { explainSql } from "./permissions-explain.ts";
import {
  bootstrapPermissionsSql,
  myPermissionsSql,
  bitsetClaimsSql,
  oneTenantClaims,
  permissionClaimHook,
  sqlCompleteOnly,
} from "./permissions-keys.ts";
import { permissionMatches } from "./permissions-matches.ts";
import {
  accessModel,
  roleScopeIs,
  rolesOf,
  tenantScope,
} from "./permissions-model.ts";
import { operationsSql } from "./permissions-operations.ts";
import { platformClaim, hasPlatformRoles } from "./permissions-platform.ts";
import { providerOf, providerSql } from "./permissions-provider.ts";
import { canReachSql } from "./permissions-reach.ts";
import {
  catalogRoleFunctions,
  rendersRoleFunctions,
} from "./permissions-roles.ts";

const SERVICE = `coalesce(auth.jwt() ->> 'role', '') = 'service_role'`;

// The organization owner role is granted and taken away only from a user's
// own session, never by an API key, OAuth client or agent.
const ROLE_GATE =
  "(better_supabase.interactive_session() or not better_supabase.interactive_only_role(can_assign.role))";

// A token with an `act` claim (a support session) acts as its subject, so it
// never carries the subject's platform permissions.
const NOT_ACTING = `(platform_can.member is distinct from auth.uid() or auth.jwt() -> 'act' is null)`;

/** Fills `{name}` placeholders of a `blocks.permissions.functions` template. */
function fill(
  template: string,
  values: Readonly<Record<string, string>>,
): string {
  return template.replaceAll(/\{(\w+)\}/g, (match, name: string) => {
    const value = values[name];

    if (value === undefined) {
      throw new TypeError(
        `blocks.permissions.functions: ${match} is not available here. Use ${Object.keys(
          values,
        )
          .map((key) => `{${key}}`)
          .join(", ")}`,
      );
    }

    return value;
  });
}

interface Names {
  readonly m: string;
  readonly tenant: string;
  readonly user: string;
  readonly role: string;
}

const WHILE_DELETING = `
-- member_can without the disabled-tenant check, for the actions a member
-- takes while the tenant waits to be purged, such as cancelling the deletion.
`;

function membershipNames(ctx: BlockSqlContext): Names {
  const tenant = ctx.of("memberships");

  return {
    m: tenant.table("memberships"),
    tenant: tenant.col("memberships", "tenant"),
    user: tenant.col("memberships", "user"),
    role: tenant.col("memberships", "role"),
  };
}

/**
 * Whether membership row `m` grants catalog permission row `p`: deny beats
 * grant beats the role default.
 */
function catalogEffective(ctx: BlockSqlContext, n: Names): string {
  const rp = ctx.table("rolePermissions");
  const fallback = `exists (select 1 from ${rp} rp where rp.${ctx.col("rolePermissions", "role")} = m.${n.role} and rp.${ctx.col("rolePermissions", "permission")} = p.${ctx.col("permissions", "id")})`;

  if (!ctx.hasTable("overrides")) {
    return fallback;
  }

  const o = ctx.table("overrides");

  return `coalesce(
      (select bool_and(o.${ctx.col("overrides", "granted")}) from ${o} o
        where o.${ctx.col("overrides", "tenant")} = m.${n.tenant}
          and o.${ctx.col("overrides", "role")} = m.${n.role}
          and o.${ctx.col("overrides", "permission")} = p.${ctx.col("permissions", "id")}),
      ${fallback}
    )`;
}

/** Whether membership row `m` grants `permission` (an SQL expression). */
function grants(ctx: BlockSqlContext, n: Names, permission: string): string {
  if (accessModel(ctx) === "roles") {
    const members = ctx.of("memberships");

    if (manyRoles(members)) {
      return `exists (select 1 from ${membershipRolesTable(members)} mr where mr.${n.tenant} = m.${n.tenant} and mr.${n.user} = m.${n.user} and better_supabase.role_grants(mr."role", ${permission}))`;
    }

    return `better_supabase.role_grants(${roleNameOf(members, "m")}, ${permission})`;
  }

  return `exists (select 1 from ${ctx.table("permissions")} p where p.${ctx.col("permissions", "key")} = ${permission} and ${catalogEffective(ctx, n)})`;
}

function rolesFunctions(ctx: BlockSqlContext): string {
  const roles = Object.entries(rolesOf(ctx));

  const cases =
    roles.length === 0
      ? "'{}'::text[]"
      : `case role
    ${roles.map(([role, keys]) => `when ${sqlString(role)} then array[${keys.map(sqlString).join(", ")}]::text[]`).join("\n    ")}
    else '{}'::text[]
  end`;

  return `
-- The roles model (blocks.permissions.roles): each role's permission keys.
create or replace function better_supabase.role_permissions(role text)
returns text[]
language sql
immutable
set search_path = ''
as $$
  select ${cases}
$$;

create or replace function better_supabase.role_grants(role text, permission text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select exists (
    select 1 from unnest(better_supabase.role_permissions(role)) g(key)
    where better_supabase.permission_matches(g.key, permission)
  )
$$;
revoke execute on function better_supabase.role_permissions(text) from public, anon, authenticated;
revoke execute on function better_supabase.role_grants(text, text) from public, anon, authenticated;
grant execute on function better_supabase.role_permissions(text) to service_role, supabase_auth_admin;
grant execute on function better_supabase.role_grants(text, text) to service_role, supabase_auth_admin;`;
}

function catalogTables(ctx: BlockSqlContext): string {
  const id = ctx.idType;

  return `
create table if not exists ${ctx.table("roles")} (
  ${ctx.col("roles", "id")} uuid primary key default gen_random_uuid(),
  ${ctx.col("roles", "key")} text not null unique
);
-- A tenant role goes in memberships, a platform role in platform assignments.
alter table ${ctx.table("roles")} add column if not exists ${ctx.col("roles", "scope")} text not null default 'tenant';
${ensureCheck(ctx.table("roles"), "roles_scope_check", `${ctx.col("roles", "scope")} in ('tenant', 'platform')`)}
create table if not exists ${ctx.table("permissions")} (
  ${ctx.col("permissions", "id")} uuid primary key default gen_random_uuid(),
  ${ctx.col("permissions", "key")} text not null unique
);
create table if not exists ${ctx.table("rolePermissions")} (
  ${ctx.col("rolePermissions", "role")} uuid not null references ${ctx.table("roles")} on delete cascade,
  ${ctx.col("rolePermissions", "permission")} uuid not null references ${ctx.table("permissions")} on delete cascade,
  primary key (${ctx.col("rolePermissions", "role")}, ${ctx.col("rolePermissions", "permission")})
);
create index if not exists role_permissions_permission_idx on ${ctx.table("rolePermissions")} (${ctx.col("rolePermissions", "permission")});
${
  ctx.hasTable("overrides")
    ? `create table if not exists ${ctx.table("overrides")} (
  ${ctx.col("overrides", "tenant")} ${id} not null,
  ${ctx.col("overrides", "role")} uuid not null references ${ctx.table("roles")} on delete cascade,
  ${ctx.col("overrides", "permission")} uuid not null references ${ctx.table("permissions")} on delete cascade,
  ${ctx.col("overrides", "granted")} boolean not null,
  primary key (${ctx.col("overrides", "tenant")}, ${ctx.col("overrides", "role")}, ${ctx.col("overrides", "permission")})
);
create index if not exists permission_overrides_role_idx on ${ctx.table("overrides")} (${ctx.col("overrides", "role")});
create index if not exists permission_overrides_permission_idx on ${ctx.table("overrides")} (${ctx.col("overrides", "permission")});`
    : ""
}
${
  ctx.hasTable("platformAssignments")
    ? `create table if not exists ${ctx.table("platformAssignments")} (
  ${ctx.col("platformAssignments", "user")} uuid not null references auth.users (id) on delete cascade,
  ${ctx.col("platformAssignments", "role")} uuid not null references ${ctx.table("roles")} on delete cascade,
  primary key (${ctx.col("platformAssignments", "user")}, ${ctx.col("platformAssignments", "role")})
);
create index if not exists platform_roles_role_idx on ${ctx.table("platformAssignments")} (${ctx.col("platformAssignments", "role")});`
    : ""
}
${[
  "roles",
  "permissions",
  "rolePermissions",
  "overrides",
  "platformAssignments",
]
  .filter((table) => ctx.hasTable(table))
  .map((table) => ctx.table(table))
  .map(
    (name) => `alter table ${name} enable row level security;
revoke all on ${name} from public, anon, authenticated;
grant all on ${name} to service_role;`,
  )
  .join("\n")}${catalogAudit(ctx)}${membershipRoleKey(ctx)}`;
}

/**
 * `member_can`, `member_permissions` and `platform_can` for the roles and
 * catalog models.
 */
function membershipFunctions(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const n = membershipNames(ctx);
  const model = accessModel(ctx);
  const active = activeMembership(ctx, "m");

  const members = ctx.of("memberships");

  const permissions =
    model === "roles" && manyRoles(members)
      ? `select coalesce((
      select array_agg(distinct k.key order by k.key) from ${n.m} m
      join ${membershipRolesTable(members)} mr on mr.${n.tenant} = m.${n.tenant} and mr.${n.user} = m.${n.user}
      cross join unnest(better_supabase.role_permissions(mr."role")) k(key)
      where m.${n.tenant} = member_permissions.tenant and m.${n.user} = member_permissions.member${active}
    ), '{}'::text[])`
      : model === "roles"
        ? `select coalesce((
      select better_supabase.role_permissions(${roleNameOf(ctx.of("memberships"), "m")}) from ${n.m} m
      where m.${n.tenant} = member_permissions.tenant and m.${n.user} = member_permissions.member${active}
    ), '{}'::text[])`
        : `select coalesce(array_agg(p.${ctx.col("permissions", "key")} order by p.${ctx.col("permissions", "key")}), '{}'::text[])
    from ${ctx.table("permissions")} p
    where exists (
      select 1 from ${n.m} m
      where m.${n.tenant} = member_permissions.tenant and m.${n.user} = member_permissions.member${active}
        and ${catalogEffective(ctx, n)}
    )`;

  // The catalog role's keys in this tenant, overrides included: the same
  // rule member_can applies to a member holding the role.
  const roleKeys =
    model === "roles"
      ? "select 1 from unnest(better_supabase.role_permissions(can_assign_as.role)) k(key) where true"
      : `select 1
        from (
          select r.${ctx.col("roles", "id")} as ${n.role}, can_assign_as.tenant as ${n.tenant}
          from ${ctx.table("roles")} r
          where r.${ctx.col("roles", "id")}::text = can_assign_as.role
        ) m
        cross join ${ctx.table("permissions")} p
        cross join lateral (select p.${ctx.col("permissions", "key")} as key) k
        where ${catalogEffective(ctx, n)}`;

  const tenantRole = roleScopeIs(ctx, "r", "tenant");

  const scoped = tenantRole
    ? `
      and exists (
        select 1 from ${ctx.table("roles")} r
        where r.${ctx.col("roles", "id")}::text = can_assign_as.role and ${tenantRole}
      )`
    : "";

  let platform = platformClaim(
    ctx,
    "platform_can.member",
    "platform_can.permission",
  );

  if (model === "catalog" && ctx.hasTable("platformAssignments")) {
    platform = `exists (
    select 1
    from ${ctx.table("platformAssignments")} a
    join ${ctx.table("rolePermissions")} rp on rp.${ctx.col("rolePermissions", "role")} = a.${ctx.col("platformAssignments", "role")}
    join ${ctx.table("permissions")} p on p.${ctx.col("permissions", "id")} = rp.${ctx.col("rolePermissions", "permission")}
    where a.${ctx.col("platformAssignments", "user")} = platform_can.member
      and p.${ctx.col("permissions", "key")} = platform_can.permission
  ) or ${platform}`;
  }

  const memberCan = (name: string, disabled: string) => `
create or replace function better_supabase.${name}(member uuid, tenant ${id}, permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member is not null
    and not better_supabase.user_disabled(member)${disabled}
    and ${capFor("member", `${name}.permission`)}
    and ${supportPermissionOpen(`${name}.permission`)}
    and exists (
      select 1 from ${n.m} m
      where m.${n.tenant} = ${name}.tenant and m.${n.user} = ${name}.member${active}
        and ${grants(ctx, n, `${name}.permission`)}
    )
$$;
`;

  return `${memberCan("member_can", "\n    and not better_supabase.tenant_disabled(tenant)")}
${WHILE_DELETING}${memberCan("member_can_while_deleting", "")}
-- The permission keys a member holds in a tenant${model === "roles" ? " (wildcards as configured)" : ""}.
create or replace function better_supabase.member_permissions(member uuid, tenant ${id})
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  ${permissions}
$$;

create or replace function better_supabase.platform_can(member uuid, permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member is not null
    and ${NOT_ACTING}
    and ${supportPlatformOpen()}
    and not better_supabase.user_disabled(member)
    and ${supportPermissionOpen("platform_can.permission")}
    and ${capFor("member", "platform_can.permission")}
    and (${platform})
$$;

create or replace function better_supabase.tenant_ids_with(permission text)
returns setof ${id}
language sql
rows 1
stable
security definer
set search_path = ''
as $$
  select m.${n.tenant}
  from ${n.m} m
  where m.${n.user} = (select auth.uid())
    and not better_supabase.user_disabled(auth.uid())
    and not better_supabase.tenant_disabled(m.${n.tenant})${active}
    and ${supportTenantMatch(`m.${n.tenant}`)}${signInMatch(ctx, `m.${n.tenant}`)}
    and better_supabase.cap_allows(tenant_ids_with.permission)
    and ${supportPermissionOpen("tenant_ids_with.permission")}
    and ${grants(ctx, n, "tenant_ids_with.permission")}
$$;

${explainSql(ctx, n, active)}

-- Members assign roles up to their own permissions: every key the role
-- grants must be one the member holds in the tenant.
create or replace function better_supabase.can_assign_as(member uuid, tenant ${id}, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member is not null
    and exists (
      select 1 from ${n.m} m
      where m.${n.tenant} = can_assign_as.tenant and m.${n.user} = can_assign_as.member${active}
    )${scoped}
    and not exists (
      ${roleKeys}
        and not coalesce(better_supabase.member_can(can_assign_as.member, can_assign_as.tenant, k.key), false)
    )
$$;

create or replace function better_supabase.can_assign(tenant ${id}, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select ${SERVICE} or (${ROLE_GATE} and better_supabase.can_assign_as(auth.uid(), can_assign.tenant, can_assign.role))
$$;
${platformCanAssign(ctx)}

create or replace function better_supabase.permission_claims(user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(m.${n.tenant}::text, to_jsonb(better_supabase.member_permissions(m.${n.user}, m.${n.tenant}))), '{}'::jsonb)
  from ${n.m} m
  where m.${n.user} = permission_claims.user_id
    and not better_supabase.user_disabled(permission_claims.user_id)
    and not better_supabase.tenant_disabled(m.${n.tenant})${active}
$$;`;
}

/** `platform_can_assign(member, role)`: the platform role ceiling. */
function platformCanAssign(ctx: BlockSqlContext): string {
  if (!hasPlatformRoles(ctx)) {
    return "";
  }

  const platformRole = roleScopeIs(ctx, "r", "platform");

  return `
-- A platform role is assignable by a member who holds every key it grants.
create or replace function better_supabase.platform_can_assign(member uuid, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member is not null
    and exists (
      select 1 from ${ctx.table("roles")} r
      where r.${ctx.col("roles", "id")}::text = platform_can_assign.role${platformRole ? ` and ${platformRole}` : ""}
    )
    and not exists (
      select 1
      from ${ctx.table("rolePermissions")} rp
      join ${ctx.table("permissions")} p on p.${ctx.col("permissions", "id")} = rp.${ctx.col("rolePermissions", "permission")}
      where rp.${ctx.col("rolePermissions", "role")}::text = platform_can_assign.role
        and not coalesce(better_supabase.platform_can(platform_can_assign.member, p.${ctx.col("permissions", "key")}), false)
    )
$$;
revoke execute on function better_supabase.platform_can_assign(uuid, text) from public, anon, authenticated;
grant execute on function better_supabase.platform_can_assign(uuid, text) to service_role;`;
}

/**
 * The authorization provider behind the `provider` model, which `add` reads
 * from the config's `authorization`. Never a default, so a project without one
 * never gets functions that call functions that don't exist.
 */
/** `canReachSql` with the provider's `idsReaching`, when it sets one. */
function canReach(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  scope: string,
): string {
  const provider =
    accessModel(ctx) === "provider" ? providerOf(ctx, layout) : undefined;

  return canReachSql({
    id: ctx.idType,
    scope,
    reaching:
      provider?.functions.idsReaching === undefined
        ? undefined
        : providerSql(provider, "idsReaching", {
            permission: "can_reach.permission",
          }),
    suspended: notSuspended(ctx, "can_reach.scope_id", "auth.uid()"),
  });
}

function providerCanAssign(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const template = ctx.modules.permissions?.functions?.canAssign;

  if (template) {
    return fill(template, {
      tenant: "can_assign.tenant",
      role: "can_assign.role",
      roles: "array[can_assign.role]::text[]",
    });
  }

  const provider = layout.accessProvider;

  if (provider?.functions.canAssign !== undefined) {
    return providerSql(provider, "canAssign", {
      tenant: "can_assign.tenant",
      role: "can_assign.role",
      roles: "array[can_assign.role]::text[]",
    });
  }

  return "false";
}

/**
 * `member_permissions` and `permission_claims` from the provider's
 * `permissionsFor`.
 */
function providerPermissions(
  ctx: BlockSqlContext,
  provider: BlockSqlAccessProvider,
): string {
  const id = ctx.idType;

  if (provider.functions.permissionsFor === undefined) {
    return `
create or replace function better_supabase.member_permissions(member uuid, tenant ${id})
returns text[]
language sql
stable
set search_path = ''
as $$
  select '{}'::text[]
$$;

create or replace function better_supabase.permission_claims(user_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '{}'::jsonb
$$;`;
  }

  const claims =
    provider.functions.memberIdsFor === undefined
      ? "select '{}'::jsonb"
      : `select coalesce(jsonb_object_agg(t.id::text, to_jsonb(better_supabase.member_permissions(permission_claims.user_id, t.id::${id}))), '{}'::jsonb)
  from ${providerSql(provider, "memberIdsFor", { user: "permission_claims.user_id" })} as t(id)
  where not better_supabase.user_disabled(permission_claims.user_id)
    and not better_supabase.tenant_disabled(t.id::${id})`;

  return `
-- The permission keys a member holds in a tenant, from the provider's permissionsFor.
create or replace function better_supabase.member_permissions(member uuid, tenant ${id})
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when member is not null
      and not better_supabase.user_disabled(member)
      and not better_supabase.tenant_disabled(tenant)${notSuspended(ctx, "tenant", "member")}
    then ${sqlCompleteOnly(provider, `coalesce((${providerSql(provider, "permissionsFor", { user: "member", tenant: "tenant" })}), '{}'::text[])`)}
    else '{}'::text[]
  end
$$;

-- { [tenant id]: permission keys } over the provider's memberIdsFor${provider.functions.memberIdsFor === undefined ? " (unset, so empty)" : ""}.
create or replace function better_supabase.permission_claims(user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  ${claims}
$$;`;
}

/** Which questions about another user the provider's templates answer. */
export function providerForUser(layout: BlockSqlLayout): {
  readonly has: boolean;
  readonly permitted: boolean;
} {
  const functions = layout.accessProvider?.functions;

  return {
    has: functions?.isPlatformFor !== undefined,
    permitted: functions?.idsWithFor !== undefined,
  };
}

/**
 * The body of `can_assign_as(member, tenant, role)` under the provider and
 * custom models: `blocks.permissions.functions.canAssignFor`, else the
 * provider's `canAssignFor`. Undefined when there is none, so nothing can check
 * a stored user's authority.
 */
function assignAsCheck(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string | undefined {
  const values = {
    user: "can_assign_as.member",
    tenant: "can_assign_as.tenant",
    role: "can_assign_as.role",
    roles: "array[can_assign_as.role]::text[]",
  };

  const template = ctx.modules.permissions?.functions?.canAssignFor;

  if (template) {
    return fill(template, values);
  }

  if (accessModel(ctx) !== "provider") {
    return undefined;
  }

  const provider = providerOf(ctx, layout);

  return provider.functions.canAssignFor === undefined
    ? undefined
    : providerSql(provider, "canAssignFor", values);
}

/** Whether `can_assign_as` exists for this access model and layout. */
export function hasCanAssignAs(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): boolean {
  const model = accessModel(ctx);

  return (
    model === "roles" ||
    model === "catalog" ||
    assignAsCheck(ctx.of("permissions"), layout) !== undefined
  );
}

/** `can_assign_as` for the provider and custom models, when it has a body. */
function assignAsFunction(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const check = assignAsCheck(ctx, layout);

  if (check === undefined) {
    return "";
  }

  return `

-- Whether member may assign role in tenant, for trusted SQL that acts later
-- for a stored user, such as accepting an invitation the inviter sent.
create or replace function better_supabase.can_assign_as(member uuid, tenant ${ctx.idType}, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member is not null
    and not better_supabase.user_disabled(member)
    and coalesce((${check}), false)
$$;
revoke execute on function better_supabase.can_assign_as(uuid, ${ctx.idType}, text) from public, anon, authenticated;`;
}

const CALLER_ONLY = `raise exception 'The provider access model answers for the caller only (blocks.permissions.model)'
      using errcode = '0A000', hint = 'ACCESS_CALLER_ONLY';`;

function notSuspended(
  ctx: BlockSqlContext,
  tenant: string,
  user: string,
): string {
  const suspended = membershipSuspended(ctx, tenant, user);

  return suspended === undefined ? "" : `\n    and not ${suspended}`;
}

function providerFunctions(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const id = ctx.idType;
  const provider = providerOf(ctx, layout);
  const forUser = providerForUser(layout);

  const idsWith = (permission: string) =>
    providerSql(provider, "idsWith", { permission });

  const platformOther = forUser.has
    ? `when member is not null then ${NOT_ACTING} and ${supportPlatformOpen()} and not better_supabase.user_disabled(member) and ${supportPermissionOpen("permission")} and coalesce((${providerSql(provider, "isPlatformFor", { user: "member", permission: "permission" })}), false)`
    : "";

  const assignFor = assignAsFunction(ctx, layout);

  const memberCan = (name: string, disabled: boolean) => {
    const other = forUser.permitted
      ? `  return not better_supabase.user_disabled(member)${disabled ? "\n      and not better_supabase.tenant_disabled(tenant)" : ""}${notSuspended(ctx, "tenant", "member")}
      and ${supportPermissionOpen("permission")}
      and tenant::text in (select t.id::text from ${providerSql(provider, "idsWithFor", { user: "member", permission: "permission" })} as t(id));`
      : CALLER_ONLY;

    return `create or replace function better_supabase.${name}(member uuid, tenant ${id}, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if member is distinct from auth.uid() then
    ${other}
  end if;
  return not better_supabase.user_disabled(member)${disabled ? "\n    and not better_supabase.tenant_disabled(tenant)" : ""}${notSuspended(ctx, "tenant", "member")}
    and better_supabase.cap_allows(permission)
    and ${supportPermissionOpen("permission")}
    and tenant::text in (select t.id::text from ${idsWith("permission")} as t(id));
end;
$$;`;
  };

  return `
-- The provider model: the authorization provider (${provider.name}) decides,
-- through authorization.functions in better-supabase.config.ts. Its caller
-- functions read auth.uid(), so member_can() and can_user() answer for
-- ${forUser.permitted || forUser.has ? "another user through its idsWithFor and isPlatformFor" : "the caller only and raise 0A000 for anyone else"}.
${memberCan("member_can", true)}
${WHILE_DELETING}${memberCan("member_can_while_deleting", false)}
${providerPermissions(ctx, provider)}

create or replace function better_supabase.platform_can(member uuid, permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when member = auth.uid() then ${NOT_ACTING} and ${supportPlatformOpen()} and not better_supabase.user_disabled(member) and better_supabase.cap_allows(permission) and ${supportPermissionOpen("permission")} and coalesce((${providerSql(provider, "isPlatform", { permission: "permission" })}), false)
    ${platformOther}
    else false
  end
$$;${assignFor}

create or replace function better_supabase.tenant_ids_with(permission text)
returns setof ${id}
language sql
rows 1
stable
security definer
set search_path = ''
as $$
  select t.id::${id} from ${idsWith("tenant_ids_with.permission")} as t(id)
  where better_supabase.cap_allows(tenant_ids_with.permission)
    and ${supportPermissionOpen("tenant_ids_with.permission")}
    and not better_supabase.user_disabled(auth.uid())
    and not better_supabase.tenant_disabled(t.id::${id})
    and ${supportTenantMatch("t.id")}${signInMatch(ctx, `t.id::${id}`)}
    ${notSuspended(ctx, `t.id::${id}`, "auth.uid()")}
$$;

-- blocks.permissions.functions.canAssign, else authorization.functions.canAssign,
-- decides who assigns which role. Without either, only the service role
-- assigns roles.
create or replace function better_supabase.can_assign(tenant ${id}, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select ${SERVICE} or (${ROLE_GATE} and coalesce((${providerCanAssign(ctx, layout)}), false))
$$;`;
}

function customFunctions(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const functions = ctx.modules.permissions?.functions ?? {};

  const missing = (
    ["can", "tenantIdsWith", "isPlatform", "canAssign"] as const
  ).filter((name) => !functions[name]);

  if (missing.length > 0) {
    throw new TypeError(
      `blocks.permissions.model 'custom' needs blocks.permissions.functions.${missing.join(", ")}`,
    );
  }

  const can = (member: string, tenant: string, permission: string) =>
    fill(functions.can!, {
      scope: sqlString(tenantScope(ctx)),
      id: tenant,
      permission,
      user: member,
    });

  const memberCan = (name: string, disabled: boolean) => `
create or replace function better_supabase.${name}(member uuid, tenant ${id}, permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when member is distinct from auth.uid() then ${supportPermissionOpen("permission")} and ${functions.canUser ? `${membershipSuspended(ctx, "tenant", "member") === undefined ? "" : `not ${membershipSuspended(ctx, "tenant", "member")} and `}coalesce((${fill(functions.canUser, { user: "member", scope: sqlString(tenantScope(ctx)), id: "tenant", permission: "permission" })}), false)` : "null::boolean"}
    else not better_supabase.user_disabled(member)${disabled ? "\n      and not better_supabase.tenant_disabled(tenant)" : ""}${notSuspended(ctx, "tenant", "member")}
      and better_supabase.cap_allows(permission)
      and ${supportPermissionOpen("permission")}
      and coalesce((${can("member", "tenant", "permission")}), false)
  end
$$;`;

  return `
-- The custom model: the app's own functions, from blocks.permissions.functions.
${memberCan("member_can", true)}
${WHILE_DELETING}${memberCan("member_can_while_deleting", false)}

create or replace function better_supabase.member_permissions(member uuid, tenant ${id})
returns text[]
language sql
stable
set search_path = ''
as $$
  select '{}'::text[]
$$;

create or replace function better_supabase.platform_can(member uuid, permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select member = auth.uid() and ${NOT_ACTING} and ${supportPlatformOpen()} and not better_supabase.user_disabled(member)
    and better_supabase.cap_allows(permission)
    and ${supportPermissionOpen("permission")}
    and coalesce((${fill(functions.isPlatform!, { permission: "permission", user: "member" })}), false)
$$;

create or replace function better_supabase.tenant_ids_with(permission text)
returns setof ${id}
language sql
rows 1
stable
security definer
set search_path = ''
as $$
  select t.id::${id} from ${fill(functions.tenantIdsWith!, { permission: "tenant_ids_with.permission" })} as t(id)
  where better_supabase.cap_allows(tenant_ids_with.permission)
    and ${supportPermissionOpen("tenant_ids_with.permission")}
    and not better_supabase.user_disabled(auth.uid())
    and not better_supabase.tenant_disabled(t.id::${id})
    and ${supportTenantMatch("t.id")}${signInMatch(ctx, `t.id::${id}`)}
    ${notSuspended(ctx, `t.id::${id}`, "auth.uid()")}
$$;

create or replace function better_supabase.can_assign(tenant ${id}, role text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select ${SERVICE} or (${ROLE_GATE} and coalesce((${fill(
    functions.canAssign!,
    {
      tenant: "can_assign.tenant",
      role: "can_assign.role",
      roles: "array[can_assign.role]::text[]",
    },
  )}), false))
$$;

create or replace function better_supabase.permission_claims(user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((${functions.permissionClaims ? fill(functions.permissionClaims, { user: "user_id" }) : "'{}'::jsonb"}), '{}'::jsonb)
$$;`;
}

function accessSql(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const id = ctx.idType;
  const model = accessModel(ctx);
  const forUser = model === "provider" ? providerForUser(layout) : undefined;
  const answersForOthers = forUser ? forUser.permitted && forUser.has : false;
  const scope = sqlString(tenantScope(ctx));
  let body: string;

  switch (model) {
    case "roles": {
      body = `${rolesFunctions(ctx)}\n${membershipFunctions(ctx)}`;
      break;
    }

    case "catalog": {
      body = `${catalogTables(ctx)}\n${membershipFunctions(ctx)}`;
      break;
    }

    case "provider": {
      body = providerFunctions(ctx, layout);
      break;
    }

    case "custom": {
      body = `${customFunctions(ctx)}${assignAsFunction(ctx, layout)}`;
      break;
    }

    default: {
      const unreachable: never = model;

      return unreachable;
    }
  }

  const defer = disabledHelpersNeedLaterTables(ctx);

  return `${schemaPreamble(ctx)}
grant usage on schema better_supabase to supabase_auth_admin;
${defer ? "set check_function_bodies = off;" : ""}${disabledHelpers(ctx)}${defer ? "\nreset check_function_bodies;" : ""}

${permissionMatches(model === "provider" ? layout.accessProvider?.wildcards : undefined)}
${delegationSql(ctx, layout)}
${operationsSql(ctx, layout)}
${body}

-- The access contract. Policies and SQL modules call these, never a model's
-- tables, so the model can change without touching them. In a policy, use
-- the set as an array, which runs once per statement and can use the tenant
-- index (\`in (select ...)\` can't):
--   using (organization_id = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
-- can() with a column argument runs once per row, even inside (select ...);
-- keep it for checks on one row and inside functions.
create or replace function better_supabase.can(scope text, scope_id ${id}, permission text)
returns boolean
language sql
stable
security definer
cost 1000
set search_path = ''
as $$
  select case
    when can.scope = 'platform' then coalesce(better_supabase.platform_can(auth.uid(), can.permission), false)
    when can.scope in (${scope}, 'tenant') then coalesce(better_supabase.member_can(auth.uid(), can.scope_id, can.permission), false)
      and ${supportTenantMatch("can.scope_id")}${signInMatch(ctx, "can.scope_id")}
    else false
  end
$$;

${canReach(ctx, layout, scope)}

-- The same question for another user, for checks such as an inviter's
-- authority at accept time. ${model === "provider" ? (answersForOthers ? "The provider model answers through the provider's idsWithFor and isPlatformFor." : "The provider model can't answer for others.") : "Null when the model can't answer for others."}
create or replace function better_supabase.can_user(member uuid, scope text, scope_id ${id}, permission text)
returns boolean
language ${model === "provider" ? "plpgsql" : "sql"}
stable
security definer
set search_path = ''
as $$${
    model === "provider" && !answersForOthers
      ? `
begin
  if member is distinct from auth.uid() then
    ${CALLER_ONLY}
  end if;
  return case`
      : model === "provider"
        ? `
begin
  return case`
        : `
  select case`
  }
    when can_user.scope = 'platform' then better_supabase.platform_can(can_user.member, can_user.permission)
    when can_user.scope in (${scope}, 'tenant') then better_supabase.member_can(can_user.member, can_user.scope_id, can_user.permission)
    else false
  end${model === "provider" ? ";\nend;" : ""}
$$;

create or replace function better_supabase.is_platform(permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(better_supabase.platform_can(auth.uid(), is_platform.permission), false)
$$;

${oneTenantClaims(ctx, layout)}
${model === "catalog" ? "" : "\n"}${myPermissionsSql(id)}${model === "roles" || model === "catalog" ? bootstrapPermissionsSql(ctx.of("memberships").fn("member_organization_ids")) : ""}${
    // After bootstrapPermissionsSql, which defines permission_bitset: this SQL
    // body calls it, and Postgres checks a SQL body when it is created.
    model === "catalog"
      ? `\n${bitsetClaimsSql(ctx.table("permissions"), ctx.col("permissions", "key"), ctx.idType)}\n`
      : ""
  }${providerGuestFunctions(ctx.installedModules, layout)}${catalogRoleFunctions(ctx)}

${[
  "permission_matches(text, text)",
  "scope_permissions(text)",
  "client_may_use(text, text)",
  "cap_allows(text)",
  "interactive_session()",
  "interactive_only(text)",
  "interactive_only_role(text)",
  "operation_permission(text)",
  `can(text, ${id}, text)`,
  `can_reach(text, ${id}, text)`,
  "tenant_ids_with(text)",
  "is_platform(text)",
  `can_assign(${id}, text)`,
  `my_permissions(${id}, text[])`,
]
  .flatMap((fn) => [
    `revoke execute on function better_supabase.${fn} from public;`,
    `grant execute on function better_supabase.${fn} to anon, authenticated, service_role;`,
  ])
  .join("\n")}
${[
  `member_can(uuid, ${id}, text)`,
  `member_can_while_deleting(uuid, ${id}, text)`,
  `member_permissions(uuid, ${id})`,
  "platform_can(uuid, text)",
  `can_user(uuid, text, ${id}, text)`,
  "permission_claims(uuid)",
  `permission_claims(uuid, ${id})`,
  ...(model === "catalog" ? [`permission_claims_bitset(uuid, ${id})`] : []),
  ...(model === "roles" || model === "catalog"
    ? [`can_assign_as(uuid, ${id}, text)`]
    : []),
]
  .flatMap((fn) => [
    `revoke execute on function better_supabase.${fn} from public, anon, authenticated;`,
    `grant execute on function better_supabase.${fn} to service_role, supabase_auth_admin;`,
  ])
  .join("\n")}

${permissionClaimHook(ctx, layout)}`;
}

export const ACCESS: BlockSqlDefinition = {
  name: "permissions",
  title: "Access contract",
  description:
    "can(), tenant_ids_with() and is_platform(): one permission contract for policies and SQL modules, over a roles list, a role and permission catalog, an authorization provider or the app's own functions (blocks.permissions.model).",
  requires: ["memberships"],
  integrates: ["invitations", "organizations", "memberships", "mfa"],
  dependencies: (layout) => {
    const model = layout.modules?.permissions?.model ?? "roles";

    return model === "roles" || model === "catalog" ? ["memberships"] : [];
  },
  target: "schema",
  modes: ["managed", "custom"],
  names: {
    options: ["platformRoleScope", "scope", "tenantRoleScope"],
    tables: {
      roles: {
        name: "roles",
        app: {},
        columns: { id: "id", key: "key", scope: "scope", tenant: "tenant_id" },
        optional: ["scope", "tenant"],
      },
      permissions: {
        name: "permissions",
        app: {},
        columns: { id: "id", key: "key" },
      },
      rolePermissions: {
        name: "role_permissions",
        app: {},
        columns: { role: "role_id", permission: "permission_id" },
      },
      overrides: {
        name: "permission_overrides",
        app: {},
        lifecycle: { tenant: "tenant" },
        columns: {
          tenant: "tenant_id",
          role: "role_id",
          permission: "permission_id",
          granted: "granted",
        },
        optionalTable: true,
      },
      platformAssignments: {
        name: "platform_roles",
        app: {},
        lifecycle: { user: "user" },
        columns: { user: "user_id", role: "role_id" },
        optionalTable: true,
      },
    },
  },
  contract: () => [
    { name: "can", args: ["text", "{id}", "text"], returns: "boolean" },
    { name: "tenant_ids_with", args: ["text"], returns: "{id}" },
    { name: "is_platform", args: ["text"], returns: "boolean" },
    {
      name: "can_user",
      args: ["uuid", "text", "{id}", "text"],
      returns: "boolean",
    },
    { name: "can_assign", args: ["{id}", "text"], returns: "boolean" },
    { name: "member_can", args: ["uuid", "{id}", "text"], returns: "boolean" },
    {
      name: "can_assign_as",
      args: ["uuid", "{id}", "text"],
      returns: "boolean",
    },
    { name: "permission_claims", args: ["uuid"], returns: "jsonb" },
  ],
  unusedPermissions: (ctx) => [
    ...(rendersRoleFunctions(ctx) ? [] : ["listRoles", "setOverride"]),
    ...(accessModel(ctx) === "provider" ? ["explain"] : []),
  ],
  data: catalogRoles,
  build: accessSql,
};
