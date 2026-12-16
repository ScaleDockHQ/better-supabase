import type { PartnersEvents } from "../../blocks/partners/events.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { fillTemplate } from "../../core/access-sql.ts";
import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  fail,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import {
  partnerChangedSql,
  partnerManagementSql,
  partnerTenantRef,
  resellerPermission,
} from "./partners-manage.ts";
import { OPERATIONS } from "./permissions-model.ts";

const EVENTS: BlockSqlEvents<PartnersEvents> = {
  "partner.assigned": {
    subject: "partners",
    payload: ["partnerId", "organizationId"],
  },
  "partner.detached": {
    subject: "partners",
    payload: ["partnerId", "organizationId"],
  },
  "partner.disabled": { subject: "partners", payload: ["partnerId"] },
  "partner.member_added": {
    subject: "partners",
    payload: ["partnerId", "userId", "role"],
  },
  "partner.member_role_changed": {
    subject: "partners",
    payload: ["partnerId", "userId", "role", "previousRole"],
  },
  "partner.member_removed": {
    subject: "partners",
    payload: ["partnerId", "userId", "role"],
  },
  "partner.tenant_created": {
    subject: "partners",
    payload: ["partnerId", "organizationId"],
  },
};

const NAMES: BlockSqlNames = {
  tables: {
    partners: {
      name: "partners",
      app: {},
      columns: {
        id: "id",
        name: "name",
        slug: "slug",
        disabledAt: "disabled_at",
      },
    },
    members: {
      name: "partner_members",
      app: {},
      columns: {
        partner: "partner_id",
        user: "user_id",
        role: "role",
        disabledAt: "disabled_at",
      },
    },
    scopes: {
      name: "partner_scopes",
      app: {},
      columns: { partner: "partner_id", scope: "scope", value: "value" },
    },
  },
  options: [
    "tenantKey",
    "assignPermission",
    "roles",
    "permissions",
    "assigns",
    "ownerRole",
  ],
  events: EVENTS,
};

interface PartnerRoles {
  readonly [role: string]: readonly string[];
}

function tenantColumn(ctx: BlockSqlContext): {
  readonly table: string;
  readonly column: string;
} {
  return partnerTenantRef(ctx);
}

function partnerRoles(ctx: BlockSqlContext): PartnerRoles {
  const value = ctx.option("roles");

  if (value === undefined) {
    return {};
  }

  if (!isRecord(value)) {
    throw new TypeError(
      "blocks.partners.options.roles must be an object of role to permission keys",
    );
  }

  const roles: Record<string, readonly string[]> = {};

  for (const [role, permissions] of Object.entries(value)) {
    if (!/^[a-z][a-z0-9_]*$/.test(role) || !Array.isArray(permissions)) {
      throw new TypeError(
        `blocks.partners.options.roles.${role} must be an array of permission keys`,
      );
    }

    roles[role] = permissions.map((permission) => {
      if (
        typeof permission !== "string" ||
        !/^[a-z][a-z0-9_.]*$/.test(permission)
      ) {
        throw new TypeError(
          `blocks.partners.options.roles.${role} has a permission key that is not a name`,
        );
      }

      return permission;
    });
  }

  return roles;
}

function roleAllows(roles: PartnerRoles): string {
  const arms = Object.entries(roles).map(
    ([role, permissions]) =>
      `when ${sqlString(role)} then partner_can.permission = any(array[${permissions.map((key) => sqlString(key)).join(", ")}]::text[])`,
  );

  if (arms.length === 0) {
    return "false";
  }

  return `case m.role ${arms.join(" ")} else false end`;
}

function providerPartnerIds(
  layout: BlockSqlLayout,
  permissionSql: string,
): string | undefined {
  const provider = layout.accessProvider;

  if (provider?.scopes?.includes("partner") !== true) {
    return undefined;
  }

  const template = provider.functions.idsWith;

  return fillTemplate("authorization.functions.idsWith", template, {
    scope: "partner",
    permission: permissionSql,
  });
}

function grantEnd(
  ctx: BlockSqlContext,
  grantSql: string,
  adminSql?: string,
): string {
  if (!ctx.installed("impersonation")) {
    return "";
  }

  const call =
    adminSql === undefined
      ? `${ctx.of("impersonation").fn("apply_support_grant_end")}(${grantSql})`
      : `${ctx.of("impersonation").fn("apply_support_grant_end")}(${grantSql}, ${adminSql})`;

  return `perform ${call};`;
}

function resellerAuthorizer(ctx: BlockSqlContext): string {
  const kinds = ctx.modules["impersonation"]?.options?.["kinds"];

  if (!isRecord(kinds) || !isRecord(kinds["reseller_support"])) {
    return "";
  }

  const kind = kinds["reseller_support"];
  const readOnly = kind["readOnly"] === true ? "true" : "false";

  const maxTtl =
    typeof kind["maxTtl"] === "string" &&
    /^[0-9][0-9a-z ]*$/.test(kind["maxTtl"])
      ? `${sqlString(kind["maxTtl"])}::interval`
      : "null::interval";

  const tenant = tenantColumn(ctx);

  const membership = ctx.installed("memberships")
    ? `and exists (
    select 1 from ${ctx.of("memberships").table("memberships")} m
    where m.${ctx.of("memberships").col("memberships", "tenant")} = organization_id
      and m.${ctx.of("memberships").col("memberships", "user")} = target
      and m.${ctx.of("memberships").col("memberships", "disabledAt")} is null
  )`
    : "";

  return `
-- Reference authorizer for a reseller_support session. Generated only when
-- impersonation declares that kind. The permission key is the app's, checked
-- through partner_can.
create or replace function ${ctx.fn("reseller_support_authorizer")}(
  admin uuid,
  target uuid,
  organization_id ${ctx.idType},
  metadata jsonb
)
returns table (kind text, read_only_forced boolean, max_ttl interval, grant_ref text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  partner uuid;
begin
  if organization_id is null then
    return;
  end if;
  select t.partner_id into partner
  from ${tenant.table} t
  where t.${tenant.column} = organization_id;
  if partner is null then
    return;
  end if;
  if not ${ctx.fn("partner_can")}(partner, ${resellerPermission(ctx)}) then
    return;
  end if;
  if not exists (
    select 1 from ${ctx.table("partners")} p
    where p.${ctx.col("partners", "id")} = partner
      and p.${ctx.col("partners", "disabledAt")} is null
  ) then
    return;
  end if;
  return query
    select 'reseller_support'::text, ${readOnly}, ${maxTtl}, 'partners/' || partner::text
    where true
    ${membership};
end;
$$;

${serviceGrant(`${ctx.fn("reseller_support_authorizer")}(uuid, uuid, ${ctx.idType}, jsonb)`)}
`;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const tenant = tenantColumn(ctx);
  const partners = ctx.table("partners");
  const members = ctx.table("members");
  const scopes = ctx.table("scopes");
  const pc = (logical: string): string => ctx.col("partners", logical);
  const mc = (logical: string): string => ctx.col("members", logical);
  const assign = ctx.permission("assign", OPERATIONS["partners.assign"]);
  const isPlatform = ctx.of("permissions").fn("is_platform");
  const ids = providerPartnerIds(layout, "partner_can.permission");

  const holds =
    ids === undefined
      ? `exists (
    select 1 from ${members} m
    where m.${mc("partner")} = partner_can.partner
      and m.${mc("user")} = auth.uid()
      and m.${mc("disabledAt")} is null
      and ${roleAllows(partnerRoles(ctx))}
  )`
      : `exists (
    select 1 from ${ids} as t(id)
    where t.id::text = partner_can.partner::text
  )`;

  const tenantIds =
    ids === undefined
      ? `select t.${tenant.column}
  from ${tenant.table} t
  join ${members} m on m.${mc("partner")} = t.partner_id
  join ${partners} p on p.${pc("id")} = t.partner_id
  where m.${mc("user")} = auth.uid()
    and m.${mc("disabledAt")} is null
    and p.${pc("disabledAt")} is null
    and ${roleAllows(partnerRoles(ctx)).replaceAll("partner_can.permission", "partner_tenant_ids.permission")}`
      : `select t.${tenant.column}
  from ${tenant.table} t
  where t.partner_id::text in (
    select x.id::text from ${providerPartnerIds(layout, "partner_tenant_ids.permission")} as x(id)
  )`;

  return `${schemaPreamble(ctx)}
-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table if not exists ${partners} (
  ${pc("id")} uuid primary key default gen_random_uuid(),
  ${pc("name")} text not null,
  ${pc("slug")} text not null unique,
  ${pc("disabledAt")} timestamptz
);

create table if not exists ${members} (
  ${mc("partner")} uuid not null references ${partners} (${pc("id")}) on delete cascade,
  ${mc("user")} uuid not null,
  ${mc("role")} text not null,
  ${mc("disabledAt")} timestamptz,
  primary key (${mc("partner")}, ${mc("user")})
);

create table if not exists ${scopes} (
  ${ctx.col("scopes", "partner")} uuid not null references ${partners} (${pc("id")}) on delete cascade,
  ${ctx.col("scopes", "scope")} text not null,
  ${ctx.col("scopes", "value")} text not null,
  primary key (${ctx.col("scopes", "partner")}, ${ctx.col("scopes", "scope")}, ${ctx.col("scopes", "value")})
);
${lockTable(partners)}
${lockTable(members)}
${lockTable(scopes)}

alter table ${tenant.table}
  add column if not exists partner_id uuid references ${partners} (${pc("id")}) on delete set null;

create index if not exists ${ctx.naming.rename("organizations_partner_id_idx")} on ${tenant.table} (partner_id);

create or replace function ${ctx.fn("partner_can")}(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if ${
    ids === undefined
      ? "not better_supabase.interactive_session()"
      : "better_supabase.interactive_only(partner_can.permission) and not better_supabase.interactive_session()"
  } then
    return false;
  end if;
  if not exists (
    select 1 from ${partners} p
    where p.${pc("id")} = partner_can.partner and p.${pc("disabledAt")} is null
  ) then
    return false;
  end if;
  return ${holds};
end;
$$;

${userGrant(`${ctx.fn("partner_can")}(uuid, text)`)}

create or replace function ${ctx.fn("partner_tenant_ids")}(permission text)
returns setof ${ctx.idType}
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
    return;
  end if;
  cached := better_supabase.memo_slot_get(slot);
  if cached is not null then
    return query
      select value::${ctx.idType}
      from jsonb_array_elements_text(cached::jsonb) as value;
    return;
  end if;
  select coalesce(jsonb_agg(q.id), '[]'::jsonb) into found
  from (${tenantIds}) as q(id);
  perform better_supabase.memo_slot_set(slot, found::text);
  return query
    select value::${ctx.idType}
    from jsonb_array_elements_text(found) as value;
end;
$$;

${userGrant(`${ctx.fn("partner_tenant_ids")}(text)`)}

create or replace function ${ctx.fn("is_partner_member")}(subject uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${members} m
    join ${partners} p on p.${pc("id")} = m.${mc("partner")}
    where m.${mc("user")} = subject
      and m.${mc("disabledAt")} is null
      and p.${pc("disabledAt")} is null
  )
$$;

${userGrant(`${ctx.fn("is_partner_member")}(uuid)`)}
${serviceGrant(`${ctx.fn("is_partner_member")}(uuid)`)}

create or replace function ${ctx.fn("assign_tenant_partner")}(tenant ${ctx.idType}, partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (${SERVICE_CALLER} or ${isPlatform}(${assign})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to assign a partner")}
  end if;
  ${loadRecordUnguarded(`select t.partner_id into previous from ${tenant.table} t where t.${tenant.column} = assign_tenant_partner.tenant for update;`, fail("PARTNERS_TENANT_MISSING", "No such tenant"), "guard before lookup")}
  if not exists (select 1 from ${partners} p where p.${pc("id")} = assign_tenant_partner.partner and p.${pc("disabledAt")} is null) then
    ${fail("PARTNERS_MISSING", "No such partner")}
  end if;
  update ${tenant.table} set partner_id = assign_tenant_partner.partner where ${tenant.column} = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    ${grantEnd(ctx, "'partners/' || previous::text")}
  end if;
  ${ctx.record({
    type: "partner.assigned",
    payload: `jsonb_build_object('partnerId', assign_tenant_partner.partner, 'organizationId', assign_tenant_partner.tenant)`,
    subject: "'partners/' || assign_tenant_partner.partner::text",
    tenant: "assign_tenant_partner.tenant",
    audit: {
      category: "configuration",
      targetType: "organization",
      recordId: "assign_tenant_partner.tenant::text",
      metadata: `jsonb_build_object('partnerId', assign_tenant_partner.partner, 'previous', previous)`,
    },
  })}
  ${partnerChangedSql(
    ctx,
    layout,
    `(select coalesce(array_agg(m.${mc("user")}), '{}'::uuid[]) from ${members} m where m.${mc("disabledAt")} is null and (m.${mc("partner")} = assign_tenant_partner.partner or m.${mc("partner")} = previous))`,
  )}
end;
$$;

${userGrant(`${ctx.fn("assign_tenant_partner")}(${ctx.idType}, uuid)`)}

create or replace function ${ctx.fn("detach_tenant_partner")}(tenant ${ctx.idType})
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (${SERVICE_CALLER} or ${isPlatform}(${assign})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to detach a partner")}
  end if;
  select t.partner_id into previous from ${tenant.table} t where t.${tenant.column} = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update ${tenant.table} set partner_id = null where ${tenant.column} = detach_tenant_partner.tenant;
  ${grantEnd(ctx, "'partners/' || previous::text")}
  ${ctx.record({
    type: "partner.detached",
    payload: `jsonb_build_object('partnerId', previous, 'organizationId', detach_tenant_partner.tenant)`,
    subject: "'partners/' || previous::text",
    tenant: "detach_tenant_partner.tenant",
    audit: {
      category: "configuration",
      targetType: "organization",
      recordId: "detach_tenant_partner.tenant::text",
      metadata: `jsonb_build_object('partnerId', previous)`,
    },
  })}
  ${partnerChangedSql(
    ctx,
    layout,
    `(select coalesce(array_agg(m.${mc("user")}), '{}'::uuid[]) from ${members} m where m.${mc("partner")} = previous and m.${mc("disabledAt")} is null)`,
  )}
end;
$$;

${userGrant(`${ctx.fn("detach_tenant_partner")}(${ctx.idType})`)}

create or replace function ${ctx.fn("disable_partner")}(partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${isPlatform}(${ctx.permission("disable", OPERATIONS["partners.disable"])})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to disable a partner")}
  end if;
  ${requireTouched(
    `update ${partners}
  set ${pc("disabledAt")} = now()
  where ${pc("id")} = disable_partner.partner and ${pc("disabledAt")} is null;`,
    "return;",
  )}
  ${grantEnd(ctx, "'partners/' || disable_partner.partner::text")}
  ${ctx.record({
    type: "partner.disabled",
    payload: `jsonb_build_object('partnerId', disable_partner.partner)`,
    subject: "'partners/' || disable_partner.partner::text",
    audit: {
      category: "configuration",
      targetType: "partner",
      recordId: "disable_partner.partner::text",
      metadata: `jsonb_build_object('partnerId', disable_partner.partner)`,
    },
  })}
  ${partnerChangedSql(
    ctx,
    layout,
    `(select coalesce(array_agg(m.${mc("user")}), '{}'::uuid[]) from ${members} m where m.${mc("partner")} = disable_partner.partner and m.${mc("disabledAt")} is null)`,
  )}
end;
$$;

${userGrant(`${ctx.fn("disable_partner")}(uuid)`)}

create or replace function ${ctx.fn("disable_partner_member")}(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${isPlatform}(${ctx.permission("disable", OPERATIONS["partners.disable"])})) then
    ${fail("PARTNERS_FORBIDDEN", "Not allowed to disable a partner member")}
  end if;
  update ${members}
  set ${mc("disabledAt")} = now()
  where ${mc("partner")} = disable_partner_member.partner
    and ${mc("user")} = disable_partner_member.subject
    and ${mc("disabledAt")} is null;
  if found then
    ${grantEnd(ctx, "'partners/' || disable_partner_member.partner::text", "disable_partner_member.subject")}
    ${partnerChangedSql(ctx, layout, `array[disable_partner_member.subject]::uuid[]`)}
  end if;
end;
$$;

${userGrant(`${ctx.fn("disable_partner_member")}(uuid, uuid)`)}

${resellerAuthorizer(ctx)}
${partnerManagementSql(ctx, layout)}
`;
}

export const PARTNERS: BlockSqlDefinition = {
  name: "partners",
  scopes: ["tenant"],
  title: "Partners",
  description:
    "Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.",
  requires: ["permissions", "organizations"],
  integrates: ["impersonation", "audit", "outbox", "sessions", "billing"],
  target: "schema",
  modes: ["managed"],
  version: 1,
  names: NAMES,
  build,
};
