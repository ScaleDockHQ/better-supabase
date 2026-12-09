import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail, raise, SERVICE_CALLER } from "../shared.ts";
import { manyRoles, membershipRolesTable } from "./membership-roles.ts";
import { checkRole, roleValue } from "./organizations-roles.ts";

/** The parts of the organizations module `transfer_ownership_for` uses. */
export interface TransferForDeps {
  readonly tenant: string;
  readonly user: string;
  readonly role: string;
  readonly memberships: string;
  readonly ownerRole: string;
  readonly former: string;
  readonly isOwner: (alias: string) => string;
  /** Refuses a disabled or deleted organization, as statements. */
  readonly active: string;
  /** Refuses a suspended new owner, as statements. */
  readonly suspendedOwner: string;
  /** `and not is_platform(key)` for `permissions.transferOwnershipPlatform`. */
  readonly platformOverride: string;
  readonly change: (user: string, kind: string) => string;
  readonly event: (
    organization: string,
    user: string,
    extra?: string,
  ) => string;
}

/**
 * `transfer_ownership_for(organization, new_owner, reason, former_role)`: the
 * service role, or platform staff with `permissions.transferOwnershipPlatform`,
 * makes `new_owner` the owner and gives every other owner `former_role` in the
 * same statement, with the reason in the audit entry. It locks the
 * organization's memberships first, so two calls can't leave two owners, and
 * runs `after_member_change` for the new owner and each demoted one.
 */
export function transferOwnershipForSql(
  ctx: BlockSqlContext,
  d: TransferForDeps,
): string {
  const id = ctx.idType;
  const many = manyRoles(ctx.of("memberships"));
  const owner = sqlString(d.ownerRole);

  const demote = many
    ? (() => {
        const mr = membershipRolesTable(ctx.of("memberships"));

        return `  insert into ${mr} (${d.tenant}, ${d.user}, "role") values (organization, new_owner, ${owner})
  on conflict do nothing;
  insert into ${mr} (${d.tenant}, ${d.user}, "role")
    select organization, p.u, former_role from unnest(v_previous) as p(u)
  on conflict do nothing;
  delete from ${mr} r where r.${d.tenant} = organization and r.${d.user} = any (v_previous) and r."role" = ${owner};
`;
      })()
    : `  update ${d.memberships} m set ${d.role} = case
      when m.${d.user} = new_owner then ${roleValue(ctx, owner, "organization")}
      else ${roleValue(ctx, "former_role", "organization")}
    end
  where m.${d.tenant} = organization
    and (m.${d.user} = new_owner or m.${d.user} = any (v_previous));
`;

  return `
-- Makes new_owner the owner for the service role or platform staff
-- (permissions.transferOwnershipPlatform), and gives every other owner
-- former_role in the same transaction; the reason goes in the audit entry.
create or replace function ${ctx.fn("transfer_ownership_for")}(organization ${id}, new_owner uuid, reason text, former_role text default ${d.former})
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_previous uuid[];
  v_member uuid;
begin
  if not (${SERVICE_CALLER})${d.platformOverride} then
    ${fail("ORGANIZATION_FORBIDDEN", "Only the service role or platform staff transfer ownership for an owner")}
  end if;
  if nullif(btrim(reason), '') is null then
    ${fail("ORGANIZATION_REASON_REQUIRED", "A reason is required", "22023")}
  end if;${d.active}${checkRole(ctx, "former_role", "organization")}
  if former_role = ${owner} or coalesce(${roleValue(ctx, "former_role", "organization")} = ${roleValue(ctx, owner, "organization")}, false) then
    ${raise("The former owners can't keep the owner role %", "22023", "ORGANIZATION_FORMER_ROLE_OWNER", "former_role")}
  end if;
  perform 1 from ${d.memberships} m where m.${d.tenant} = organization order by m.${d.user} for update;
  if not exists (select 1 from ${d.memberships} m where m.${d.tenant} = organization and m.${d.user} = new_owner) then
    ${fail("ORGANIZATION_NOT_MEMBER", "The new owner must be a member", "P0002")}
  end if;
  if better_supabase.user_disabled(new_owner) then
    ${fail("ORGANIZATION_FORBIDDEN", "The new owner is disabled")}
  end if;${d.suspendedOwner}
  select coalesce(array_agg(m.${d.user}), '{}') into v_previous from ${d.memberships} m
  where m.${d.tenant} = organization and m.${d.user} <> new_owner and ${d.isOwner("m")};
${demote}  ${d.change("new_owner", "owner")}
  foreach v_member in array v_previous loop
    ${d.change("v_member", "role")}
  end loop;
  ${ctx.record({ type: "organization.ownership_transferred", payload: d.event("organization", "new_owner", `, 'role', ${owner}, 'previousOwnerIds', to_jsonb(v_previous), 'reason', reason`), subject: "'organizations/' || organization::text", tenant: "organization", audit: { category: "membership", targetType: "user", recordId: "new_owner::text" } })}
  return true;
end;
$$;
`;
}
