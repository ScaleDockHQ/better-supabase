import type { BlockSqlContext } from "../context.ts";
import type { InviteTable } from "./invitations-tables.ts";

import { MAX_BATCH } from "../../core/batch-limit.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  endedSessionCheck,
  extraFieldsJson,
  organizationMissing,
  SERVICE_CALLER,
} from "../shared.ts";
import { onAcceptInvite, onAcceptParam } from "./invitations-on-accept.ts";
import {
  invitePlatform,
  platformAssignment,
  tenantRole,
} from "./invitations-roles.ts";
import {
  openFilter,
  optionalCol,
  platformTable,
  raise,
  tenantTable,
} from "./invitations-tables.ts";
import { assignableRole } from "./organizations-roles.ts";
import { OPERATIONS } from "./permissions-model.ts";

/**
 * The invitation's organization: its id plus
 * `blocks.invitations.options.previewColumns` when the organizations module is
 * installed.
 */
export function organizationJson(ctx: BlockSqlContext, tenant: string): string {
  if (!ctx.installed("organizations")) {
    return `jsonb_build_object('id', ${tenant})`;
  }

  const organizations = ctx.of("organizations");
  const id = organizations.col("organizations", "id");

  const columns = ctx.list("previewColumns", ["name"]).map((column) => {
    if (!/^[A-Za-z_][A-Za-z0-9_$]*$/.test(column)) {
      throw new TypeError(
        `blocks.invitations.options.previewColumns: "${column}" is not a valid column`,
      );
    }

    return `, ${sqlString(column)}, o.${sqlIdent(column)}`;
  });

  return `(select jsonb_build_object('id', o.${id}${columns.join("")})
      from ${organizations.table("organizations")} o where o.${id} = ${tenant})`;
}

/**
 * The inviter's id and public profile fields (as in `notification_actors`) when
 * the profiles module is installed and the table has `invitedBy`; `undefined`
 * otherwise.
 */
function inviterJson(
  ctx: BlockSqlContext,
  t: InviteTable,
  row: string,
): string | undefined {
  if (!ctx.installed("profiles") || !t.has("invitedBy")) {
    return undefined;
  }

  const profiles = ctx.of("profiles");
  const p = (logical: string) => profiles.col("profiles", logical);

  const fields = (
    ["username", "fullName", "firstName", "lastName", "avatar"] as const
  )
    .filter((logical) => profiles.has("profiles", logical))
    .map((logical) => `, '${logical}', pr.${p(logical)}`)
    .join("");

  return `(select jsonb_build_object('id', pr.${p("key")}${fields})
      from ${profiles.table("profiles")} pr where pr.${p("key")} = ${row}.${t.col("invitedBy")})`;
}

/** The `invitation_preview_extra(uuid)` hook's signature, for `to_regprocedure`. */
const extraHook = (ctx: BlockSqlContext): string =>
  sqlString(`${ctx.hookTarget("invitation_preview_extra")}(uuid)`);

/**
 * `invitation_extra(invitation)`: the keys the app's `invitation_preview_extra`
 * hook returns, or `{}` without the hook.
 */
export function invitationExtra(ctx: BlockSqlContext): string {
  return `
-- The keys an invitation_preview_extra(invitation uuid) hook returns for an
-- invitation, such as a role's display name; {} without the hook. The
-- module's functions merge them into every invitation they return.
create or replace function ${ctx.fn("invitation_extra")}(invitation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  hook regprocedure := to_regprocedure(${extraHook(ctx)});
  extra jsonb;
begin
  if hook is null or invitation is null then
    return '{}'::jsonb;
  end if;
  -- Not a literal name, so plpgsql_check passes without the hook.
  execute format('select %s($1)', hook::oid::regproc) into extra using invitation;
  return coalesce(extra, '{}'::jsonb);
end;
$$;
revoke execute on function ${ctx.fn("invitation_extra")}(uuid) from public, anon, authenticated;
`;
}

/**
 * The invitation as returned to the inviter and the invitee, with the inviter's
 * profile fields and the `invitation_preview_extra` keys; the token only right
 * after creating it.
 */
export function inviteJson(
  ctx: BlockSqlContext,
  t: InviteTable,
  row: string,
  token: string,
  tenant: string | null,
): string {
  const c = (logical: string) => `${row}.${t.col(logical)}`;
  const inviter = inviterJson(ctx, t, row);

  return `(jsonb_build_object(
    'id', ${c("id")},
    'tenant', ${tenant ?? "null"},
    'email', ${c("email")},
    'role', ${c("role")},
    'expires_at', ${c("expiresAt")},
    'created_at', ${optionalCol(t, row, "createdAt", "null")},
    'invited_by', ${optionalCol(t, row, "invitedBy", "null")},
    'organization', ${tenant === null ? "null" : organizationJson(ctx, tenant)},
    'prefill', ${optionalCol(t, row, "prefill", "'{}'::jsonb")},${
      inviter
        ? `
    'inviter', ${inviter},`
        : ""
    }
    'token', ${token}${extraFieldsJson(row, t.extras)}
  ) || ${ctx.fn("invitation_extra")}(${c("id")}))`;
}

/**
 * `my_invitations()`: the caller's open invitations without their tokens, with
 * the organization and the `invitation_preview_extra` keys.
 */
export function myInvitations(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const p = platformTable(ctx);

  const confirmed = ctx.flag("requireConfirmedEmail", true)
    ? " and u.email_confirmed_at is not null"
    : "";

  const rows = (table: InviteTable, tenant: string | null) => {
    const open = openFilter(table, "i");

    return `select ${inviteJson(ctx, table, "i", "null", tenant)} - 'token' as invitation, i.${table.col("id")} as id, i.${table.col("expiresAt")} as expires_at
    from ${table.table} i
    where lower(i.${table.col("email")}) = invitee_email
      and i.${table.col("expiresAt")} >= now()${open ? ` and ${open}` : ""}${table.only("i")}`;
  };

  return `
-- The caller's open invitations, for an in-app inbox: the invitation without
-- its token, its organization (id plus previewColumns) and the keys an
-- invitation_preview_extra(invitation uuid) hook adds.
create or replace function ${ctx.fn("my_invitations")}()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  invitee_email text;
  result jsonb := '[]'::jsonb;
begin${endedSessionCheck(ctx)}
  select lower(u.email) into invitee_email
  from auth.users u
  where u.id = auth.uid()${confirmed};
  if invitee_email is null then
    return result;
  end if;
  select coalesce(jsonb_agg(x.invitation order by x.expires_at), '[]'::jsonb)
  into result
  from (
    ${rows(t, `i.${t.col("tenant")}`)}${
      p
        ? `
    union all
    ${rows(p, null)}`
        : ""
    }
  ) x;
  return result;
end;
$$;
`;
}

/**
 * `update_invitation`: a new email, role, prefill or `on_accept` roles and
 * teams for an open invitation that has not expired, with the checks
 * `invite_member` makes. The token and expiry stay.
 */
export function updateInvitation(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const p = platformTable(ctx);
  const c = (logical: string) => t.col(logical);
  const fail = raise;
  const tenantMembers = ctx.of("memberships");
  const m = tenantMembers.table("memberships");
  const mt = tenantMembers.col("memberships", "tenant");
  const mu = tenantMembers.col("memberships", "user");
  const { stored, unknownRole } = tenantRole(ctx);
  const open = openFilter(t, "i");

  /**
   * Writes the changes into row variable `next`, a copy of the current row, so
   * each value takes the column's own type, then updates the row from it.
   */
  const write = (
    table: InviteTable,
    current: string,
    next: string,
    role: string,
  ) => {
    const col = (logical: string) => table.col(logical);

    const prefill = table.has("prefill")
      ? `
    if prefill is not null then
      ${next}.${col("prefill")} := prefill;
    end if;`
      : "";

    return `${next} := ${current};
    if invitee_email is not null then
      ${next}.${col("email")} := lower(btrim(invitee_email));
    end if;
    if invitee_role is not null then
      ${next}.${col("role")} := ${role};
    end if;${prefill}
    update ${table.table} i
    set ${col("email")} = ${next}.${col("email")},
      ${col("role")} = ${next}.${col("role")}${
        table.has("prefill")
          ? `,
      ${col("prefill")} = ${next}.${col("prefill")}`
          : ""
      }
    where i.${col("id")} = invitation_id
    returning * into ${next};`;
  };

  let platformEdit = "";

  if (p) {
    const pc = (logical: string) => p.col(logical);
    const pOpen = openFilter(p, "i");
    const assignment = platformAssignment(ctx);
    const role = assignment.value("invitee_role");

    const ceiling = (stored: string) =>
      assignment.canAssign("auth.uid()", `(${stored})`);

    const newCeiling = ceiling(role);
    const oldCeiling = ceiling(`platform_current.${pc("role")}`);
    platformEdit = `
    select * into platform_current from ${p.table} i
    where i.${pc("id")} = invitation_id${pOpen ? ` and ${pOpen}` : ""}${p.only("i")}
    for update;
    if platform_current.${pc("id")} is not null then${
      onAcceptParam(ctx).param === ""
        ? ""
        : `
      if on_accept is not null then
        ${fail("INVITATION_ON_ACCEPT_INVALID", "A platform invitation grants no roles or teams on accept")}
      end if;`
    }
      -- A caller who can't read the platform invitation, as its select
      -- policy decides, gets the answer an id that doesn't exist gets.
      if not service and not (select ${ctx.fn("platform_invitations_readable")}()) then
        ${fail("INVITATION_INVALID", "No open invitation %", "invitation_id")}
      end if;
      if platform_current.${pc("expiresAt")} < now() then
        ${fail("INVITATION_EXPIRED", "The invitation has expired; resend it to renew it")}
      end if;
      if not service and not ${ctx.scope.platform(invitePlatform(ctx))} then
        ${fail("INVITATION_FORBIDDEN", "Not allowed to invite platform users")}
      end if;
      if invitee_role is not null and ${role} is null then
        ${fail("INVITATION_ROLE_UNKNOWN", "Unknown platform role %", "invitee_role")}
      end if;
      ${
        newCeiling && oldCeiling
          ? `if not service and (not ${oldCeiling} or (invitee_role is not null and not ${newCeiling})) then
        ${fail("INVITATION_ROLE_FORBIDDEN", "That role is above your own")}
      end if;`
          : "-- No platform role ceiling: holding the invite permission is enough."
      }
      if invitee_email is not null then
        delete from ${p.table} i
        where lower(i.${pc("email")}) = lower(btrim(invitee_email))
          and i.${pc("id")} <> invitation_id${pOpen ? ` and ${pOpen}` : ""}${p.only("i")};
      end if;
      ${write(p, "platform_current", "platform_updated", role)}
      ${ctx.record({ type: "invitation.updated", payload: `jsonb_build_object('invitationId', platform_updated.${pc("id")}, 'organizationId', null, 'email', platform_updated.${pc("email")}, 'role', platform_updated.${pc("role")})`, subject: `'invitations/' || platform_updated.${pc("id")}::text`, audit: { category: "membership", targetType: "invitation", recordId: `platform_updated.${pc("id")}::text` } })}
      return ${inviteJson(ctx, p, "platform_updated", "null", null)} - 'token';
    end if;`;
  }

  return `
-- A new email, role or prefill for an open invitation that has not expired;
-- null keeps the current value. The caller needs what invite_member needs, and may assign
-- both the current and the new role. The token and expiry stay, and another
-- open invitation for the new email is replaced. on_accept replaces the roles
-- or teams it names, with the checks invite_member makes. Returns the
-- invitation without its token.
drop function if exists ${ctx.fn("update_invitation")}(uuid, text, text, jsonb${onAcceptParam(ctx).type === "" ? ", jsonb" : ""});
create or replace function ${ctx.fn("update_invitation")}(
  invitation_id uuid,
  invitee_email text default null,
  invitee_role text default null,
  prefill jsonb default null${onAcceptParam(ctx).param}
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  service boolean := ${SERVICE_CALLER};
  current_invite ${t.table};
  updated ${t.table};
  tenant ${ctx.idType};${p ? `\n  platform_current ${p.table};\n  platform_updated ${p.table};` : ""}
begin${endedSessionCheck(ctx)}
  if invitee_email is not null and btrim(invitee_email) = '' then
    ${fail("INVITATION_INVALID", "The email address is empty")}
  end if;
  select * into current_invite from ${t.table} i
  where i.${c("id")} = invitation_id${open ? ` and ${open}` : ""}${t.only("i")}
  for update;
  if current_invite.${c("id")} is null then${platformEdit}
    ${fail("INVITATION_INVALID", "No open invitation %", "invitation_id")}
  end if;
  -- A caller who can't read the invitation, as its select policy decides,
  -- gets the answer an id that doesn't exist gets.
  if not service and not (current_invite.${c("tenant")} in (select ${ctx.fn("invitation_tenant_ids")}())) then
    ${fail("INVITATION_INVALID", "No open invitation %", "invitation_id")}
  end if;
  if current_invite.${c("expiresAt")} < now() then
    ${fail("INVITATION_EXPIRED", "The invitation has expired; resend it to renew it")}
  end if;
  tenant := current_invite.${c("tenant")};
  if not service and not coalesce(better_supabase.member_can(auth.uid(), tenant, ${ctx.permission("invite", OPERATIONS["invitations.invite"])}), false) then
    ${fail("INVITATION_FORBIDDEN", "Not allowed to invite members")}
  end if;
  if better_supabase.tenant_disabled(tenant) or ${organizationMissing(ctx, "tenant")} then
    ${fail("INVITATION_INVALID", "The organization is not active")}
  end if;
  if invitee_role is not null and ${unknownRole} then
    ${fail("INVITATION_ROLE_UNKNOWN", "Unknown role %", "invitee_role")}
  end if;
  if not service and (
    not better_supabase.can_assign(tenant, ${assignableRole(ctx, `current_invite.${c("role")}`)})
    or (invitee_role is not null and not better_supabase.can_assign(tenant, ${assignableRole(ctx, `(${stored})`)}))
  ) then
    ${fail("INVITATION_ROLE_FORBIDDEN", "That role is above your own")}
  end if;
  if invitee_email is not null and exists (
    select 1 from ${m} m join auth.users u on u.id = m.${mu}
    where m.${mt} = tenant and lower(u.email) = lower(btrim(invitee_email))
  ) then
    ${fail("INVITATION_ALREADY_MEMBER", "% is already a member", "invitee_email")}
  end if;
  if invitee_email is not null then
    delete from ${t.table} i
    where i.${c("tenant")} = tenant
      and lower(i.${c("email")}) = lower(btrim(invitee_email))
      and i.${c("id")} <> invitation_id${open ? `\n      and ${open}` : ""};
  end if;
${onAcceptInvite(ctx, t, "current_invite", true)}
  ${write(t, "current_invite", "updated", stored)}
  ${ctx.record({ type: "invitation.updated", payload: `jsonb_build_object('invitationId', updated.${c("id")}, 'organizationId', tenant::text, 'email', updated.${c("email")}, 'role', updated.${c("role")})`, subject: `'invitations/' || updated.${c("id")}::text`, tenant: "tenant", audit: { category: "membership", targetType: "invitation", recordId: `updated.${c("id")}::text` } })}
  return ${inviteJson(ctx, t, "updated", "null", `updated.${c("tenant")}`)} - 'token';
end;
$$;
`;
}

/**
 * `resend_invitations`: `resend_invitation` for each of `invitation_ids` in one
 * call, all or nothing, in the order given.
 */
export function resendInvitations(
  ctx: BlockSqlContext,
  validFor: string,
): string {
  return `
-- resend_invitation for up to ${String(MAX_BATCH)} invitations in one call, all or nothing;
-- returns each invitation with its new token, in the order given.
create or replace function ${ctx.fn("resend_invitations")}(invitation_ids uuid[], valid_for interval default ${validFor})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_sent jsonb := '[]'::jsonb;
begin${endedSessionCheck(ctx)}
  if coalesce(cardinality(invitation_ids), 0) > ${String(MAX_BATCH)} then
    ${raise("INVITATION_INVALID", `Resend at most ${String(MAX_BATCH)} invitations in one call`)}
  end if;
  for v_id in select x from unnest(invitation_ids) with ordinality u(x, n) where x is not null group by x order by min(n) loop
    v_sent := v_sent || jsonb_build_array(${ctx.fn("resend_invitation")}(v_id, valid_for));
  end loop;
  return v_sent;
end;
$$;
`;
}
