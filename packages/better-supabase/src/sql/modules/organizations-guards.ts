import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail } from "../shared.ts";
import { assignableRole } from "./organizations-roles.ts";

/** A write made as the client, which the memberships guards check. */
const CLIENT_WRITE = "current_user in ('anon', 'authenticated')";

/**
 * `permissions.insertMember` (tenant) and `insertMemberPlatform` (platform):
 * keys that let a client insert a membership row directly, such as an admin who
 * seats an existing user without an invitation. Neither is named by default,
 * and then no client inserts one.
 */
function insertKeys(ctx: BlockSqlContext): {
  readonly tenant: string | undefined;
  readonly platform: string | undefined;
} {
  return {
    tenant: ctx.namedKey("insertMember"),
    platform: ctx.namedKey("insertMemberPlatform"),
  };
}

/** Whether the app named a key that lets a client insert a membership. */
export function clientInserts(ctx: BlockSqlContext): boolean {
  const keys = insertKeys(ctx);

  return keys.tenant !== undefined || keys.platform !== undefined;
}

/**
 * The identity checks on the memberships table, in both `assignmentGuard`
 * modes: a client never moves a membership to another user or tenant, and never
 * inserts one unless the app named an insert key the caller holds for the row's
 * organization. Invitations and the module's security definer functions seat
 * members; they run as the module's owner and pass. In module mode they run
 * inside the role guard's trigger, so the table gains no row trigger.
 */
function identityChecks(
  ctx: BlockSqlContext,
  n: { readonly tenant: string; readonly user: string },
): string {
  const moved = `new.${n.user} is distinct from old.${n.user} or new.${n.tenant} is distinct from old.${n.tenant}`;

  const refuseMove = fail(
    "ORGANIZATION_MEMBER_IDENTITY",
    "A membership keeps its user and organization",
    "42501",
  );

  if (clientInserts(ctx)) {
    return `
  if tg_op = 'INSERT' then
    perform ${ctx.fn("guard_membership_insert")}(new.${n.tenant});
  elsif ${moved} then
    ${refuseMove}
  end if;`;
  }

  return `
  if tg_op = 'INSERT' then
    ${fail("ORGANIZATION_MEMBER_INSERT", "Add members through an invitation or the organization functions", "42501")}
  end if;
  if ${moved} then
    ${refuseMove}
  end if;`;
}

/**
 * The insert check as the module's owner, so the client needs no rights on the
 * permission tables: the caller holds the tenant key for the row's own
 * organization, or the platform key. It only raises, so a direct call reveals
 * nothing.
 */
function insertCheck(ctx: BlockSqlContext): string {
  const keys = insertKeys(ctx);

  const holds = [
    ...(keys.tenant === undefined
      ? []
      : [ctx.can("tenant", "target_tenant", sqlString(keys.tenant))]),
    ...(keys.platform === undefined
      ? []
      : [ctx.scope.platform(sqlString(keys.platform))]),
  ].join(" or ");

  return `
-- blocks.organizations.permissions.insertMember: a client inserts a
-- membership only into an organization where it holds the key.
create or replace function ${ctx.fn("guard_membership_insert")}(target_tenant ${ctx.idType})
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${holds}) then
    ${fail("ORGANIZATION_MEMBER_INSERT", "You may not add members to this organization", "42501")}
  end if;
end;
$$;
revoke execute on function ${ctx.fn("guard_membership_insert")}(${ctx.idType}) from public, anon;
grant execute on function ${ctx.fn("guard_membership_insert")}(${ctx.idType}) to authenticated, service_role;
`;
}

/**
 * The identity guard as its own trigger, for `assignmentGuard: "external"`,
 * where the module's role guard is removed.
 */
export function membershipIdentityGuard(
  ctx: BlockSqlContext,
  n: { readonly m: string; readonly tenant: string; readonly user: string },
): string {
  return `${clientInserts(ctx) ? insertCheck(ctx) : ""}
-- Security invoker, so current_user is the role that wrote the row.
create or replace function ${ctx.fn("guard_membership_identity")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not (${CLIENT_WRITE}) then
    return new;
  end if;${identityChecks(ctx, n)}
  return new;
end;
$$;
drop trigger if exists ${ctx.trigger("membership_identity_guard")} on ${n.m};
create trigger ${ctx.trigger("membership_identity_guard")} before insert or update on ${n.m}
  for each row execute function ${ctx.fn("guard_membership_identity")}();
comment on trigger ${ctx.trigger("membership_identity_guard")} on ${n.m} is ${sqlString(`better-supabase:guards(${n.tenant}, ${n.user})`)};
revoke execute on function ${ctx.fn("guard_membership_identity")}() from public, anon, authenticated;
`;
}

/**
 * The role guard, with the identity checks: no client inserts a membership
 * (unless an insert key allows it, and then the role ceiling still applies),
 * moves one, grants a role above their own permissions (can_assign), demotes
 * someone above them, or changes their own role.
 */
export function membershipRoleGuard(
  ctx: BlockSqlContext,
  n: {
    readonly m: string;
    readonly tenant: string;
    readonly user: string;
    readonly role: string;
  },
  disabledAt: string | undefined,
): string {
  const inserts = clientInserts(ctx);

  return `${inserts ? insertCheck(ctx) : ""}
-- No client inserts a membership, moves one to another user or tenant, grants
-- a role above their own permissions (can_assign), demotes
-- someone above them, or changes their own role. Only writes made as anon or
-- authenticated are checked: the service role, direct admin connections and
-- security definer functions (the module's own and the app's, which check
-- their own ceilings) pass.
-- The checks, as the module's owner, so the client needs no rights on the
-- roles tables. It only raises, so a direct call reveals nothing.
create or replace function ${ctx.fn("guard_membership_role")}(target_tenant ${ctx.idType}, target_member uuid, target_role text, previous_tenant ${ctx.idType}, previous_role text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if target_member = auth.uid() then
    ${fail("ORGANIZATION_SELF_ROLE", "You cannot change your own role")}
  end if;
  if not better_supabase.can_assign(target_tenant, ${assignableRole(ctx, "target_role")})
    or (previous_tenant is not null and not better_supabase.can_assign(previous_tenant, ${assignableRole(ctx, "previous_role")})) then
    ${fail("ORGANIZATION_ROLE_CEILING", "That role is above your own")}
  end if;
end;
$$;
revoke execute on function ${ctx.fn("guard_membership_role")}(${ctx.idType}, uuid, text, ${ctx.idType}, text) from public, anon;
grant execute on function ${ctx.fn("guard_membership_role")}(${ctx.idType}, uuid, text, ${ctx.idType}, text) to authenticated, service_role;

-- Security invoker, so current_user is the role that wrote the row.
create or replace function ${ctx.fn("guard_membership")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not (${CLIENT_WRITE}) then
    return new;
  end if;${identityChecks(ctx, n)}
  if ${inserts ? "tg_op = 'UPDATE' and " : ""}new.${n.role} is not distinct from old.${n.role}${disabledAt === undefined ? "" : ` and new.${disabledAt} is not distinct from old.${disabledAt}`} then
    return new;
  end if;
  perform ${ctx.fn("guard_membership_role")}(
    new.${n.tenant}, new.${n.user}, new.${n.role}::text,
    ${inserts ? `case when tg_op = 'UPDATE' then old.${n.tenant} end` : `old.${n.tenant}`}, ${inserts ? `case when tg_op = 'UPDATE' then old.${n.role}::text end` : `old.${n.role}::text`}
  );
  return new;
end;
$$;
drop trigger if exists ${ctx.trigger("organization_role_guard")} on ${n.m};
create trigger ${ctx.trigger("organization_role_guard")} before insert or update on ${n.m}
  for each row execute function ${ctx.fn("guard_membership")}();
comment on trigger ${ctx.trigger("organization_role_guard")} on ${n.m} is ${sqlString(`better-supabase:guards(${n.tenant}, ${n.user}, ${n.role}${disabledAt === undefined ? "" : `, ${disabledAt}`})`)};
revoke execute on function ${ctx.fn("guard_membership")}() from public, anon, authenticated;
-- The identity checks run in the trigger above; the separate trigger is only
-- for assignmentGuard "external".
drop trigger if exists ${ctx.trigger("membership_identity_guard")} on ${n.m};
drop function if exists ${ctx.fn("guard_membership_identity")}();
`;
}
