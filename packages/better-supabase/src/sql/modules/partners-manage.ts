import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout } from "../module-types.ts";

import { fillTemplate } from "../../core/access-sql.ts";
import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";
import { columnRef, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { subscriptionSourceOf } from "./billing-webhook.ts";
import { keysetBefore } from "./keyset.ts";
import { roleValue } from "./organizations-roles.ts";

/** The tenant id column: `tenantKey`, or the organizations module's id. */
export function partnerTenantRef(ctx: BlockSqlContext): {
  readonly table: string;
  readonly column: string;
} {
  const configured = ctx.of("partners").option("tenantKey");

  if (typeof configured === "string") {
    return columnRef("blocks.partners.options.tenantKey", configured);
  }

  const orgs = ctx.of("organizations");

  return {
    table: orgs.table("organizations"),
    column: orgs.col("organizations", "id"),
  };
}

const PERMISSION_KEY = /^[a-z][a-zA-Z0-9_.]*$/;

/** Logical keys of `blocks.partners.options.permissions`, and their defaults. */
export const PARTNER_PERMISSIONS = {
  organizationRead: "partner.organization.read",
  organizationCreate: "partner.organization.create",
  memberManage: "partner.member.manage",
  contractOffer: "partner.contract.offer",
  commissionRead: "partner.commission.read",
  auditRead: "partner.auditLog.read",
  userImpersonate: "partner.user.impersonate",
} as const;

export type PartnerPermissionKey = keyof typeof PARTNER_PERMISSIONS;

/** A configured partner permission, or its default, as a SQL string literal. */
export function partnerPermission(
  ctx: BlockSqlContext,
  key: PartnerPermissionKey,
): string {
  const raw = ctx.option("permissions");

  const override =
    isRecord(raw) && typeof raw[key] === "string" ? raw[key] : undefined;

  const value = override ?? PARTNER_PERMISSIONS[key];

  if (!PERMISSION_KEY.test(value)) {
    throw new TypeError(
      `blocks.partners.options.permissions.${key} must be a permission key`,
    );
  }

  return sqlString(value);
}

/**
 * The permission `reseller_support_authorizer` checks. The kind's own
 * `permission` wins, then the partners block's `userImpersonate` key.
 */
export function resellerPermission(ctx: BlockSqlContext): string {
  const kinds = ctx.modules["impersonation"]?.options?.["kinds"];
  const kind = isRecord(kinds) ? kinds["reseller_support"] : undefined;
  const permission = isRecord(kind) ? kind["permission"] : undefined;

  if (typeof permission === "string") {
    if (!PERMISSION_KEY.test(permission)) {
      throw new TypeError(
        "blocks.impersonation.options.kinds.reseller_support.permission must be a permission key",
      );
    }

    return sqlString(permission);
  }

  return partnerPermission(ctx, "userImpersonate");
}

function ownerRole(ctx: BlockSqlContext): string {
  const value = ctx.option("ownerRole");

  if (value === undefined) {
    return "partner_owner";
  }

  if (typeof value !== "string" || !PERMISSION_KEY.test(value)) {
    throw new TypeError(
      "blocks.partners.options.ownerRole must be a role name",
    );
  }

  return value;
}

function assignsOf(
  ctx: BlockSqlContext,
): Readonly<Record<string, readonly string[]>> {
  const value = ctx.option("assigns");

  if (value === undefined) {
    return {};
  }

  if (!isRecord(value)) {
    throw new TypeError(
      "blocks.partners.options.assigns must be an object of role to roles that may assign it",
    );
  }

  const assigns: Record<string, readonly string[]> = {};

  for (const [role, allowed] of Object.entries(value)) {
    if (
      !Array.isArray(allowed) ||
      !allowed.every((item) => typeof item === "string")
    ) {
      throw new TypeError(
        `blocks.partners.options.assigns.${role} must be a list of role names`,
      );
    }

    assigns[role] = allowed;
  }

  return assigns;
}

/** Drops the partner tenant memo and bumps authorization versions for `users`. */
export function partnerChangedSql(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  usersSql: string,
): string {
  const bump = layout.authzVersionsProvider?.bump;

  const versions =
    bump === undefined
      ? ctx.installed("sessions")
        ? `perform better_supabase.bump_authz_versions(${usersSql});`
        : ""
      : `perform (${fillTemplate("authorization.versions.bump", bump, { users: usersSql })});`;

  return `perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  ${versions}`;
}

function memberUsers(
  members: string,
  partner: string,
  user: string,
  disabled: string,
  partnerSql: string,
): string {
  return `(
    select coalesce(array_agg(m.${user}), '{}'::uuid[])
    from ${members} m
    where m.${partner} = ${partnerSql} and m.${disabled} is null
  )`;
}

/**
 * Member management, partner-created tenants, the metadata read and the partner
 * audit read. None of this adds a policy branch to a tenant table.
 */
export function partnerManagementSql(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const partners = ctx.table("partners");
  const members = ctx.table("members");
  const pc = (logical: string): string => ctx.col("partners", logical);
  const mc = (logical: string): string => ctx.col("members", logical);
  const manage = partnerPermission(ctx, "memberManage");
  const create = partnerPermission(ctx, "organizationCreate");
  const read = partnerPermission(ctx, "organizationRead");
  const auditKey = partnerPermission(ctx, "auditRead");
  const owner = sqlString(ownerRole(ctx));
  const assign = ctx.permission("assign", "partners.assign");
  const isPlatform = ctx.of("permissions").fn("is_platform");
  const canAssign = layout.accessProvider?.functions.canAssign;

  const assignGate = (roleSql: string, partnerSql: string): string => {
    if (canAssign !== undefined && canAssign !== "") {
      return `if not (${SERVICE_CALLER} or coalesce((${fillTemplate(
        "authorization.functions.canAssign",
        canAssign,
        {
          tenant: partnerSql,
          role: roleSql,
          roles: `array[${roleSql}]::text[]`,
          scope: sqlString("partner"),
        },
      )}), false)) then
    ${fail("PARTNERS_ASSIGN", "Not allowed to assign that partner role")}
  end if;`;
    }

    const arms = Object.entries(assignsOf(ctx)).map(
      ([role, allowed]) =>
        `when ${sqlString(role)} then ${
          allowed.length === 0
            ? "'{}'::text[]"
            : `array[${allowed.map((item) => sqlString(item)).join(", ")}]::text[]`
        }`,
    );

    const allowed =
      arms.length === 0
        ? "'{}'::text[]"
        : `case ${roleSql} ${arms.join(" ")} else '{}'::text[] end`;

    return `if not (${SERVICE_CALLER}) and not exists (
    select 1 from ${members} m
    where m.${mc("partner")} = ${partnerSql}
      and m.${mc("user")} = auth.uid()
      and m.${mc("disabledAt")} is null
      and m.${mc("role")} = any (${allowed})
  ) then
    ${fail("PARTNERS_ASSIGN", "Not allowed to assign that partner role")}
  end if;`;
  };

  const lastOwner = (partnerSql: string, userSql: string): string => `
  if (
    select count(*) from ${members} m
    where m.${mc("partner")} = ${partnerSql}
      and m.${mc("role")} = ${owner}
      and m.${mc("disabledAt")} is null
      and m.${mc("user")} is distinct from ${userSql}
  ) < 1 then
    ${fail("PARTNERS_LAST_OWNER", "A partner keeps at least one owner")}
  end if;`;

  const ownerOnly = `
  if not (${SERVICE_CALLER} or ${isPlatform}(${assign})) then
    ${fail("PARTNERS_OWNER", "Only a platform permission assigns or removes the owner role")}
  end if;`;

  const orgs = ctx.of("organizations");
  const org = orgs.table("organizations");
  const name = orgs.col("organizations", "name");

  const slug = orgs.has("organizations", "slug")
    ? orgs.col("organizations", "slug")
    : undefined;

  const created = orgs.has("organizations", "createdAt")
    ? orgs.col("organizations", "createdAt")
    : undefined;

  const disabled = orgs.has("organizations", "disabledAt")
    ? orgs.col("organizations", "disabledAt")
    : undefined;

  // billing_subscriptions exists only when subscriptions are stored by the
  // webhook. The sync engine reads Stripe's schema instead, so plan and
  // status stay null there.
  const billingContext = ctx.installed("billing")
    ? ctx.of("billing")
    : undefined;

  const billing =
    billingContext !== undefined &&
    subscriptionSourceOf(billingContext) === "webhook"
      ? billingContext
      : undefined;

  const plan =
    billing?.has("subscriptions", "plan") === true
      ? `sub.${billing.col("subscriptions", "plan")}`
      : "null::text";

  const status =
    billing === undefined
      ? "null::text"
      : `sub.${billing.col("subscriptions", "status")}`;

  const subscriptionJoin =
    billing === undefined
      ? ""
      : `left join lateral (
    select ${billing.has("subscriptions", "plan") ? billing.col("subscriptions", "plan") : "null::text as plan"}, ${billing.col("subscriptions", "status")}
    from ${billing.table("subscriptions")} s
    where s.${billing.col("subscriptions", "tenant")} = t.${orgs.col("organizations", "id")}
    order by s.${billing.col("subscriptions", "eventAt")} desc nulls last
    limit 1
  ) sub on true`;

  const membership = ctx.installed("memberships")
    ? (() => {
        const ship = ctx.of("memberships");
        const table = ship.table("memberships");
        const tenant = ship.col("memberships", "tenant");
        const user = ship.col("memberships", "user");
        const role = ship.col("memberships", "role");
        const ownerRoleName = orgs.text("ownerRole", "owner");

        return `
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      ${fail("PARTNERS_OWNER_MISSING", "No user has that email")}
    end if;
    insert into ${table} (${tenant}, ${user}, ${role})
    values (organization, owner, ${roleValue(ctx, sqlString(ownerRoleName), "organization")});
  end if;`;
      })()
    : "";

  const audit =
    ctx.installed("audit") && ctx.of("audit").has("log", "grantRef")
      ? partnerAuditSql(ctx, auditKey)
      : "";

  return `
create or replace function ${ctx.fn("add_partner_member")}(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.fn("partner_can")}(partner, ${manage})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to manage partner members")}
  end if;
  if role = ${owner} then
    ${ownerOnly}
  else
    ${assignGate("role", "add_partner_member.partner")}
  end if;
  insert into ${members} (${mc("partner")}, ${mc("user")}, ${mc("role")})
  values (partner, subject, role);
  ${partnerChangedSql(ctx, layout, `array[add_partner_member.subject]::uuid[]`)}
  ${ctx.record({
    type: "partner.member_added",
    payload: `jsonb_build_object('partnerId', add_partner_member.partner, 'userId', add_partner_member.subject, 'role', add_partner_member.role)`,
    subject: "'partners/' || add_partner_member.partner::text",
    audit: {
      category: "membership",
      targetType: "user",
      recordId: "add_partner_member.subject::text",
      metadata: `jsonb_build_object('role', add_partner_member.role)`,
    },
  })}
end;
$$;

${userGrant(`${ctx.fn("add_partner_member")}(uuid, uuid, text)`)}

create or replace function ${ctx.fn("set_partner_member_role")}(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (${SERVICE_CALLER} or ${ctx.fn("partner_can")}(partner, ${manage})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to manage partner members")}
  end if;
  select m.${mc("role")} into previous
  from ${members} m
  where m.${mc("partner")} = set_partner_member_role.partner
    and m.${mc("user")} = set_partner_member_role.subject
    and m.${mc("disabledAt")} is null
  for update;
  if previous is null then
    ${fail("PARTNERS_MEMBER_MISSING", "That user is not an active member of the partner")}
  end if;
  if previous = ${owner} or role = ${owner} then
    ${ownerOnly}
  else
    ${assignGate("role", "set_partner_member_role.partner")}
  end if;
  if previous = ${owner} and role is distinct from ${owner} then
    ${lastOwner("set_partner_member_role.partner", "set_partner_member_role.subject")}
  end if;
  update ${members}
  set ${mc("role")} = set_partner_member_role.role
  where ${mc("partner")} = set_partner_member_role.partner
    and ${mc("user")} = set_partner_member_role.subject;
  ${ctx.installed("impersonation") ? `perform ${ctx.of("impersonation").fn("apply_support_grant_end")}('partners/' || set_partner_member_role.partner::text, set_partner_member_role.subject);` : ""}
  ${partnerChangedSql(ctx, layout, `array[set_partner_member_role.subject]::uuid[]`)}
  ${ctx.record({
    type: "partner.member_role_changed",
    payload: `jsonb_build_object('partnerId', set_partner_member_role.partner, 'userId', set_partner_member_role.subject, 'role', set_partner_member_role.role, 'previousRole', previous)`,
    subject: "'partners/' || set_partner_member_role.partner::text",
    audit: {
      category: "membership",
      targetType: "user",
      recordId: "set_partner_member_role.subject::text",
      metadata: `jsonb_build_object('role', set_partner_member_role.role, 'previousRole', previous)`,
    },
  })}
end;
$$;

${userGrant(`${ctx.fn("set_partner_member_role")}(uuid, uuid, text)`)}

create or replace function ${ctx.fn("remove_partner_member")}(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (${SERVICE_CALLER} or ${ctx.fn("partner_can")}(partner, ${manage})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to manage partner members")}
  end if;
  select m.${mc("role")} into previous
  from ${members} m
  where m.${mc("partner")} = remove_partner_member.partner
    and m.${mc("user")} = remove_partner_member.subject
    and m.${mc("disabledAt")} is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = ${owner} then
    ${ownerOnly}
    ${lastOwner("remove_partner_member.partner", "remove_partner_member.subject")}
  else
    ${assignGate("previous", "remove_partner_member.partner")}
  end if;
  delete from ${members}
  where ${mc("partner")} = remove_partner_member.partner
    and ${mc("user")} = remove_partner_member.subject;
  ${ctx.installed("impersonation") ? `perform ${ctx.of("impersonation").fn("apply_support_grant_end")}('partners/' || remove_partner_member.partner::text, remove_partner_member.subject);` : ""}
  ${partnerChangedSql(ctx, layout, `array[remove_partner_member.subject]::uuid[]`)}
  ${ctx.record({
    type: "partner.member_removed",
    payload: `jsonb_build_object('partnerId', remove_partner_member.partner, 'userId', remove_partner_member.subject, 'role', previous)`,
    subject: "'partners/' || remove_partner_member.partner::text",
    audit: {
      category: "membership",
      targetType: "user",
      recordId: "remove_partner_member.subject::text",
      metadata: `jsonb_build_object('role', previous)`,
    },
  })}
end;
$$;

${userGrant(`${ctx.fn("remove_partner_member")}(uuid, uuid)`)}

create or replace function ${ctx.fn("create_partner_tenant")}(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns ${ctx.idType}
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization ${ctx.idType};
  owner uuid;
begin
  if not (${SERVICE_CALLER} or ${ctx.fn("partner_can")}(partner, ${create})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to create a tenant for this partner")}
  end if;
  if not exists (
    select 1 from ${partners} p
    where p.${pc("id")} = create_partner_tenant.partner and p.${pc("disabledAt")} is null
  ) then
    ${fail("PARTNERS_MISSING", "No such partner")}
  end if;
  insert into ${org} (${name}${slug === undefined ? "" : `, ${slug}`}, partner_id)
  values (create_partner_tenant.name${slug === undefined ? "" : ", create_partner_tenant.slug"}, create_partner_tenant.partner)
  returning ${orgs.col("organizations", "id")} into organization;
  ${membership}
  ${partnerChangedSql(
    ctx,
    layout,
    memberUsers(
      members,
      mc("partner"),
      mc("user"),
      mc("disabledAt"),
      "create_partner_tenant.partner",
    ),
  )}
  ${ctx.record({
    type: "partner.tenant_created",
    payload: `jsonb_build_object('partnerId', create_partner_tenant.partner, 'organizationId', organization)`,
    subject: "'partners/' || create_partner_tenant.partner::text",
    tenant: "organization",
    audit: {
      category: "configuration",
      targetType: "organization",
      recordId: "organization::text",
      metadata: `jsonb_build_object('partnerId', create_partner_tenant.partner)`,
    },
  })}
  return organization;
end;
$$;

${userGrant(`${ctx.fn("create_partner_tenant")}(uuid, text, text, text)`)}

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function ${ctx.fn("partner_tenants")}(permission text default ${read})
returns table (
  id ${ctx.idType},
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t.${orgs.col("organizations", "id")},
    t.${name},
    ${slug === undefined ? "null::text" : `t.${slug}`},
    t.partner_id,
    ${created === undefined ? "null::timestamptz" : `t.${created}`},
    ${disabled === undefined ? "null::timestamptz" : `t.${disabled}`},
    ${plan},
    ${status}
  from ${org} t
  ${subscriptionJoin}
  where t.${orgs.col("organizations", "id")} in (
    select ${ctx.fn("partner_tenant_ids")}(partner_tenants.permission)
  )
$$;

${userGrant(`${ctx.fn("partner_tenants")}(text)`)}
${audit}`;
}

function partnerAuditSql(ctx: BlockSqlContext, auditKey: string): string {
  const log = ctx.of("audit");
  const table = log.table("log");

  const column = (logical: string, fallback: string): string =>
    log.has("log", logical) ? `l.${log.col("log", logical)}` : fallback;

  const at = column("occurredAt", "null::timestamptz");
  const id = column("id", "null::bigint");

  // Newest first; before and before_id (the last entry's occurred_at and id)
  // page back. Audit log ids are bigints.
  return `
drop function if exists ${ctx.fn("partner_audit")}(uuid, timestamptz, integer);
create or replace function ${ctx.fn("partner_audit")}(
  partner uuid,
  before timestamptz default null,
  page_limit integer default 50,
  before_id bigint default null
)
returns table (
  id bigint,
  occurred_at timestamptz,
  event_type text,
  support_kind text,
  grant_ref text,
  summary text,
  actor uuid
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.fn("partner_can")}(partner_audit.partner, ${auditKey})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to read this partner's audit")}
  end if;
  return query
    select
      ${id},
      ${at},
      ${column("eventType", "null::text")},
      ${column("supportKind", "null::text")},
      ${column("grantRef", "null::text")},
      ${column("summary", "null::text")},
      ${column("actor", "null::uuid")}
    from ${table} l
    where l.${log.col("log", "grantRef")} = 'partners/' || partner_audit.partner::text
      and ${keysetBefore(at, id, "partner_audit.before", "partner_audit.before_id", "0")}
    order by 2 desc, 1 desc
    limit page_limit;
end;
$$;

${userGrant(`${ctx.fn("partner_audit")}(uuid, timestamptz, integer, bigint)`)}`;
}
