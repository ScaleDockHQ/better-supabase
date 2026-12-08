import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail } from "../shared.ts";
import { assignableRole } from "./organizations-roles.ts";

/** A write made as the client, which the memberships guards check. */
const CLIENT_WRITE = "current_user in ('anon', 'authenticated')";

/**
 * The identity checks on the memberships table, in both `assignmentGuard`
 * modes: a client never moves a membership to another user or tenant, and never
 * inserts one. Invitations and the module's security definer functions seat
 * members; they run as the module's owner and pass. In module mode they run
 * inside the role guard's trigger, so the table gains no row trigger.
 */
function identityChecks(n: {
  readonly tenant: string;
  readonly user: string;
}): string {
  return `
  if tg_op = 'INSERT' then
    ${fail("ORGANIZATION_MEMBER_INSERT", "Add members through an invitation or the organization functions", "42501")}
  end if;
  if new.${n.user} is distinct from old.${n.user} or new.${n.tenant} is distinct from old.${n.tenant} then
    ${fail("ORGANIZATION_MEMBER_IDENTITY", "A membership keeps its user and organization", "42501")}
  end if;`;
}

/**
 * The identity guard as its own trigger, for `assignmentGuard: "external"`,
 * where the module's role guard is removed.
 */
export function membershipIdentityGuard(
  ctx: BlockSqlContext,
  n: { readonly m: string; readonly tenant: string; readonly user: string },
): string {
  return `
-- Security invoker, so current_user is the role that wrote the row.
create or replace function ${ctx.fn("guard_membership_identity")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not (${CLIENT_WRITE}) then
    return new;
  end if;${identityChecks(n)}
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
 * The role guard, with the identity checks: no client inserts a membership,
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
  return `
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
  end if;${identityChecks(n)}
  if new.${n.role} is not distinct from old.${n.role}${disabledAt === undefined ? "" : ` and new.${disabledAt} is not distinct from old.${disabledAt}`} then
    return new;
  end if;
  perform ${ctx.fn("guard_membership_role")}(
    new.${n.tenant}, new.${n.user}, new.${n.role}::text,
    old.${n.tenant}, old.${n.role}::text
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
