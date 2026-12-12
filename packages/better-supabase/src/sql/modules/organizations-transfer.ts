import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail, raise, SERVICE_CALLER } from "../shared.ts";
import { manyRoles, membershipRolesTable } from "./membership-roles.ts";
import { roleNameOf } from "./memberships.ts";
import { checkRole, roleValue } from "./organizations-roles.ts";

export interface TransferGuardDeps {
  readonly tenant: string;
  readonly user: string;
  readonly m: string;
}

export function suspendedOwnerSql(
  d: TransferGuardDeps,
  disabledAt: string | undefined,
): string {
  return disabledAt === undefined
    ? ""
    : `
  if exists (select 1 from ${d.m} m where m.${d.tenant} = organization and m.${d.user} = new_owner and m.${disabledAt} is not null) then
    ${fail("ORGANIZATION_MEMBER_SUSPENDED", "The new owner is suspended")}
  end if;`;
}

function newOwnerRoleSql(ctx: BlockSqlContext, d: TransferGuardDeps): string {
  const roles = ctx.list("transferOwnershipRoles", []);

  if (roles.length === 0) {
    return "";
  }

  const allowed = `array[${roles.map((role) => sqlString(role)).join(", ")}]::text[]`;

  const holds = manyRoles(ctx.of("memberships"))
    ? `exists (select 1 from ${membershipRolesTable(ctx.of("memberships"))} mr where mr.${d.tenant} = organization and mr.${d.user} = new_owner and mr."role" = any (${allowed}))`
    : `exists (select 1 from ${d.m} m where m.${d.tenant} = organization and m.${d.user} = new_owner and ${roleNameOf(ctx.of("memberships"), "m")} = any (${allowed}))`;

  return `
  if not ${holds} then
    ${fail("ORGANIZATION_NEW_OWNER_ROLE", "The new owner must hold a role that may receive ownership")}
  end if;`;
}

const SIGN_IN_WINDOW = /^[1-9]\d* (?:seconds?|minutes?|hours?|days?)$/u;

function recentSignInSql(ctx: BlockSqlContext): string {
  const within = ctx.text("transferOwnershipSignedInWithin", "");

  if (within === "") {
    return "";
  }

  if (!SIGN_IN_WINDOW.test(within)) {
    throw new TypeError(
      `blocks.organizations.options.transferOwnershipSignedInWithin must be a positive interval such as "10 minutes", got ${JSON.stringify(within)}`,
    );
  }

  return `
  if not (${SERVICE_CALLER}) and coalesce((
    select to_timestamp(max((a.entry ->> 'timestamp')::double precision))
    from jsonb_array_elements(case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end) a(entry)
    where jsonb_typeof(a.entry) = 'object' and jsonb_typeof(a.entry -> 'timestamp') = 'number'
  ) < now() - ${sqlString(within)}::interval, true) then
    ${fail("ORGANIZATION_REAUTHENTICATION_REQUIRED", "Sign in again to transfer ownership", "28000")}
  end if;`;
}

export function transferGuardsSql(
  ctx: BlockSqlContext,
  d: TransferGuardDeps,
): string {
  return `${recentSignInSql(ctx)}${newOwnerRoleSql(ctx, d)}
  ${beforeTransferHook(ctx)}`;
}

function beforeTransferHook(ctx: BlockSqlContext): string {
  return ctx.hook("before_ownership_transfer", [
    [ctx.idType, "organization"],
    ["uuid", "new_owner"],
    ["text", "former_role"],
  ]);
}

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
  ${beforeTransferHook(ctx)}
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
