import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { ScimSqlNames } from "./sso-scim-sql.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import {
  conflict,
  memberAddedRecord,
  SERVICE_CALLER,
  schemaPreamble,
  lockTable,
  fail,
  raise,
} from "../shared.ts";
import { roleNameOf } from "./memberships.ts";
import { roleValue } from "./organizations-roles.ts";
import {
  accessModel,
  moduleOperations,
  roleNames,
} from "./permissions-model.ts";
import { contract } from "./sso-contract.ts";
import { NAMES } from "./sso-names.ts";
import { appRowJson, scimSql, scimSyncLogSql } from "./sso-scim-sql.ts";

const PREFIX = /^_[a-z0-9][a-z0-9-]{0,61}$/;

// Lowercase labels of letters, digits and inner hyphens, and a TLD of letters
// or an IDNA A-label (xn--). The domain column holds them lowercased, so a
// comparison ignores case.
const DOMAIN =
  "^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+([a-z]{2,63}|xn--[a-z0-9]([a-z0-9-]{0,57}[a-z0-9])?)$";

// A label with hyphens in its third and fourth place is reserved for an
// encoding (RFC 5891 §4.2.3.1); only xn-- (IDNA) is one.
const RESERVED_LABEL = "(^|[.])(?!xn--)[a-z0-9]{2}--";

const domainOk = (value: string): string =>
  `(length(${value}) <= 253 and ${value} ~ ${sqlString(DOMAIN)} and ${value} !~ ${sqlString(RESERVED_LABEL)})`;

interface Roles {
  readonly owner: string;
  /** Roles SCIM and auto-join may assign, highest first. */
  readonly order: readonly string[];
  readonly fallback: string;
  readonly groups: readonly (readonly [string, string])[];
}

function rolesFor(ctx: BlockSqlContext): Roles {
  const model = accessModel(ctx);
  const listed = model === "roles" || model === "catalog";

  if (!listed && ctx.option("roleOrder") === undefined) {
    throw new TypeError(
      `blocks.sso assigns membership roles. Under blocks.permissions.model "${model}" the roles are not in the config, so list the roles SCIM and auto-join may assign in blocks.sso.options.roleOrder, highest first`,
    );
  }

  const owner = ctx.installed("organizations")
    ? ctx.of("organizations").text("ownerRole", "owner")
    : "owner";

  const order = ctx.list(
    "roleOrder",
    listed ? roleNames(ctx).filter((role) => role !== owner) : [],
  );

  if (order.includes(owner)) {
    throw new TypeError(
      `blocks.sso.options.roleOrder must not include the owner role "${owner}"`,
    );
  }

  const fallback = ctx.text("defaultRole", "member");
  const where = "blocks.sso.options";

  if (!order.includes(fallback)) {
    throw new TypeError(
      `${where}.defaultRole "${fallback}" must be one of roleOrder (${order.join(", ")})`,
    );
  }

  const option = ctx.option("groupRoles") ?? {};

  if (typeof option !== "object" || Array.isArray(option)) {
    throw new TypeError(
      `${where}.groupRoles must map SCIM group names to roles`,
    );
  }

  const groups = Object.entries(option).map(([name, role]) => {
    if (typeof role !== "string" || !order.includes(role)) {
      throw new TypeError(
        `${where}.groupRoles["${name}"] must be one of roleOrder (${order.join(", ")})`,
      );
    }

    return [name.toLowerCase(), role] as const;
  });

  return { owner, order, fallback, groups };
}

function prefixOf(ctx: BlockSqlContext): string {
  const prefix = ctx.text("txtPrefix", "_better-supabase");

  if (!PREFIX.test(prefix)) {
    throw new TypeError(
      "blocks.sso.options.txtPrefix must start with an underscore and hold lowercase letters, digits or dashes",
    );
  }

  return prefix;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const roles = rolesFor(ctx);
  const prefix = prefixOf(ctx);
  const fn = (name: string): string => ctx.fn(name);
  const d = ctx.table("domains");
  const p = ctx.table("providers");
  const u = ctx.table("scimUsers");
  const g = ctx.table("scimGroups");
  const gm = ctx.table("scimMembers");
  const cd = (c: string): string => ctx.col("domains", c);
  const cp = (c: string): string => ctx.col("providers", c);
  const cu = (c: string): string => ctx.col("scimUsers", c);
  const cg = (c: string): string => ctx.col("scimGroups", c);
  const cm = (c: string): string => ctx.col("scimMembers", c);
  const permissions = moduleOperations("sso");
  const key = ctx.permission("manage", permissions.manage);
  const can = (tenant: string): string => ctx.can("tenant", tenant, key);

  const actorCan = (tenant: string, actor: string): string =>
    `(${actor} is null or ${ctx.scope.canUser(actor, tenant, key)})`;

  const tenant = ctx.of("memberships");
  const m = tenant.table("memberships");
  const mt = tenant.col("memberships", "tenant");
  const mu = tenant.col("memberships", "user");
  const mr = tenant.col("memberships", "role");
  const roleName = roleNameOf(tenant, "mm");
  const assignable = `array[${roles.order.map(sqlString).join(", ")}]::text[]`;

  const groupValues =
    roles.groups.length === 0
      ? "select null::text as name, null::text as role where false"
      : `values ${roles.groups.map(([name, role]) => `(${sqlString(name)}, ${sqlString(role)})`).join(", ")}`;

  const recordName = (domain: string): string =>
    `${sqlString(`${prefix}.`)} || ${domain}`;

  const has = (table: string, column: string): boolean =>
    ctx.has(table, column);

  const line = (table: string, column: string, type: string): string =>
    has(table, column) ? `  ${ctx.col(table, column)} ${type},\n` : "";

  const ownKey = (table: string, name: string, columns: string): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(ctx.naming.rename(name))} on ${ctx.table(table)} (${columns});`;

  const domainJson = (row: string): string =>
    ctx.owns("domains")
      ? `to_jsonb(${row}) - ${sqlString(ctx.col("domains", "token").replaceAll('"', ""))}`
      : appRowJson(ctx, "domains", row, {}, ["token"]);

  const providerJson = (row: string, whole = row): string =>
    ctx.owns("providers")
      ? `to_jsonb(${whole})`
      : appRowJson(ctx, "providers", row, {}, []);

  const provided: [string, string][] = [
    ["id", "register_sso_provider.provider"],
    ["tenant", "register_sso_provider.tenant"],
  ];

  if (!ctx.owns("providers")) {
    provided.push(["type", ctx.cast("providers", "type", "'saml'")]);
  }

  if (has("providers", "metadataUrl")) {
    provided.push(["metadataUrl", "register_sso_provider.metadata_url"]);
  }

  const providerColumns = [...provided.map(([column]) => column), "domains"]
    .map(cp)
    .join(", ");

  const providerValues = provided.map(([, value]) => value).join(", ");

  const providerSet = ["metadataUrl", "domains"]
    .filter((column) => has("providers", column))
    .map((column) => `${cp(column)} = excluded.${cp(column)}`)
    .join(", ");

  const scimMissing = (
    table: "scimUsers" | "scimGroups",
    alias: string,
  ): Record<string, string> => ({
    updatedAt: `${alias}.${ctx.col(table, "createdAt")}`,
  });

  const asText = (table: string, value: string): string =>
    ctx.owns(table) ? value : `${value}::text`;

  const withRecord = (row: string): string =>
    `${domainJson(row)} || jsonb_build_object('record', jsonb_build_object('type', 'TXT', 'name', ${recordName(`${row}.${cd("domain")}`)}, 'value', 'better-supabase-domain-verification=' || ${row}.${cd("token")}))`;

  const domainPage = {
    name: "page_organization_domains",
    from: d,
    alias: "x",
    where: [
      `x.${cd("tenant")} = page_organization_domains.tenant`,
      filterAny("verified", `(x.${cd("verifiedAt")} is not null)::text`),
      filterAny("enforceSso", `x.${cd("enforceSso")}::text`),
      filterAny("autoJoinRole", `x.${cd("autoJoinRole")}::text`),
      `(v_search is null or x.${cd("domain")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${cd("domain")}`, dir: "asc", type: "text" },
      { expr: `x.${cd("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      domain: [
        { expr: `x.${cd("domain")}`, dir: "asc", type: "text" },
        { expr: `x.${cd("id")}`, dir: "asc", type: "uuid" },
      ],
      verifiedAt: [
        { expr: `x.${cd("verifiedAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${cd("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      verified: `(x.${cd("verifiedAt")} is not null)::text`,
      enforceSso: `x.${cd("enforceSso")}::text`,
    },
    rowJson: withRecord("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("SSO_INVALID", message, "22023"),
  } as const;

  const providerPage = {
    name: "page_sso_providers",
    from: p,
    alias: "x",
    where: [
      `x.${cp("tenant")} = page_sso_providers.tenant`,
      filterAny("type", `x.${cp("type")}::text`),
    ],
    keys: [
      { expr: `x.${cp("createdAt")}`, dir: "asc", type: "timestamptz" },
      { expr: `x.${cp("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${cp("createdAt")}`, dir: "asc", type: "timestamptz" },
        { expr: `x.${cp("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { type: `x.${cp("type")}::text` },
    rowJson: providerJson("x", "x.*"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("SSO_INVALID", message, "22023"),
  } as const;

  const memberEvent = (type: string, extra = ""): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_tenant::text, 'userId', v_user${extra})`,
      subject: "'organizations/' || v_tenant::text",
      tenant: "v_tenant",
      audit: {
        category: "membership",
        targetType: "user",
        recordId: "v_user::text",
      },
    });

  const domainEvent = (type: string, actor: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${cd("tenant")}::text, 'domainId', v_row.${cd("id")}, 'domain', v_row.${cd("domain")}, 'userId', ${actor})`,
      subject: `'organizations/' || v_row.${cd("tenant")}::text`,
      tenant: `v_row.${cd("tenant")}`,
      audit: {
        category: "security",
        targetType: "domain",
        recordId: `v_row.${cd("id")}::text`,
        targetLabel: `v_row.${cd("domain")}`,
        actor,
      },
    });

  const providerEvent = (type: string, actor: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${cp("tenant")}::text, 'providerId', v_row.${cp("id")}, 'domains', to_jsonb(v_row.${cp("domains")}), 'userId', ${actor})`,
      subject: `'organizations/' || v_row.${cp("tenant")}::text`,
      tenant: `v_row.${cp("tenant")}`,
      audit: {
        category: "security",
        targetType: "sso_provider",
        recordId: `v_row.${cp("id")}::text`,
        actor,
      },
    });

  const emailDomain = (email: string): string =>
    `lower(split_part(${email}, '@', 2))`;

  // Supabase Auth stores a SAML account's identity with provider
  // `sso:<provider id>`; these are the tenant's.
  const providerKeys = (tenantExpr: string): string =>
    `(select 'sso:' || sp.${cp("id")}::text from ${p} sp where sp.${cp("tenant")} = ${tenantExpr})`;

  const sessions = ctx.installed("sessions");

  const verifiedFor = (tenantExpr: string, email: string): string =>
    `exists (select 1 from ${d} vd where vd.${cd("tenant")} = ${tenantExpr} and vd.${cd("verifiedAt")} is not null and vd.${cd("domain")} = ${emailDomain(email)})`;

  const serviceOnly = (what: string): string => `if not (${SERVICE_CALLER}) then
    ${fail("SSO_FORBIDDEN", `Only the service role ${what}`)}
  end if;`;

  const names: ScimSqlNames = {
    id,
    fn,
    users: u,
    groups: g,
    members: gm,
    cu,
    cg,
    cm,
    serviceOnly,
    verifiedFor,
    providerKeys,
    has,
    role: (value) => ctx.cast("scimGroups", "role", value),
    row: (table, alias) =>
      ctx.owns(table)
        ? `to_jsonb(${alias}.*)`
        : appRowJson(ctx, table, alias, scimMissing(table, alias), []),
    record: (type, tenantId, row) =>
      ctx.record({
        type,
        payload: `jsonb_build_object('organizationId', ${tenantId}::text, ${sqlString(type.startsWith("scim_user.") ? "scimUserId" : "scimGroupId")}, ${row})`,
        subject: `'organizations/' || ${tenantId}::text`,
        tenant: tenantId,
        audit: {
          category: "security",
          targetType: type.slice(0, type.indexOf(".")),
          recordId: `${row}::text`,
        },
      }),
  };

  return `${schemaPreamble(ctx)}
grant usage on schema better_supabase to supabase_auth_admin;

-- Email domains an organization claims. A domain is verified once a DNS TXT
-- record ${prefix}.<domain> holds its token; one organization holds each
-- verified domain.
create table if not exists ${d} (
  ${cd("id")} uuid primary key default gen_random_uuid(),
  ${cd("tenant")} ${id} not null,
  ${cd("domain")} text not null check (${domainOk(cd("domain"))}),
  ${cd("token")} text not null default replace(gen_random_uuid()::text, '-', ''),
  ${cd("verifiedAt")} timestamptz,
  ${cd("autoJoinRole")} text check (${cd("autoJoinRole")} = any (${assignable})),
  ${cd("enforceSso")} boolean not null default false,
${line("domains", "createdBy", "uuid references auth.users (id) on delete set null default auth.uid()")}${line("domains", "createdAt", "timestamptz not null default now()")}  unique (${cd("tenant")}, ${cd("domain")}),
  check (not ${cd("enforceSso")} or ${cd("verifiedAt")} is not null)
);
create unique index if not exists ${sqlIdent(`${ctx.tableName("domains").name}_verified_idx`)} on ${d} (${cd("domain")}) where ${cd("verifiedAt")} is not null;
${has("domains", "createdBy") ? `create index if not exists ${sqlIdent(`${ctx.tableName("domains").name}_created_by_idx`)} on ${d} (${cd("createdBy")}) where ${cd("createdBy")} is not null;\n` : ""}${lockTable(d)}${ownKey("domains", "bsb_organization_domains_tenant_domain_key", `${cd("tenant")}, ${cd("domain")}`)}

-- SAML identity providers registered with Supabase Auth for an organization.
create table if not exists ${p} (
  ${cp("id")} uuid primary key,
  ${cp("tenant")} ${id} not null,
  ${cp("type")} text not null default 'saml' check (${cp("type")} = 'saml'),
${line("providers", "metadataUrl", "text")}  ${cp("domains")} text[] not null default '{}',
  ${cp("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${ctx.tableName("providers").name}_tenant_idx`)} on ${p} (${cp("tenant")});
${lockTable(p)}${ownKey("providers", "bsb_organization_sso_providers_id_key", cp("id"))}

-- SCIM 2.0 users and groups per organization, written by the SCIM handler.
-- A user links to an account that signed in through one of the
-- organization's SAML providers, by externalId (the NameID) or else by email
-- at a verified domain; groups map to roles.
create table if not exists ${u} (
  ${cu("id")} uuid primary key default gen_random_uuid(),
  ${cu("tenant")} ${id} not null,
  ${cu("user")} uuid references auth.users (id) on delete set null,
  ${cu("externalId")} text,
  ${cu("userName")} text not null check (length(${cu("userName")}) between 1 and 320),
${line("scimUsers", "displayName", "text")}${line("scimUsers", "givenName", "text")}${line("scimUsers", "familyName", "text")}  ${cu("email")} text,
  ${cu("emails")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${cu("emails")}) = 'array'),
  ${cu("active")} boolean not null default true,
  ${cu("version")} integer not null default 1,
  ${cu("createdAt")} timestamptz not null default now()${has("scimUsers", "updatedAt") ? `,\n  ${cu("updatedAt")} timestamptz not null default now()` : ""}
);
create unique index if not exists scim_users_user_name_idx on ${u} (${cu("tenant")}, lower(${cu("userName")}));
create unique index if not exists scim_users_external_id_idx on ${u} (${cu("tenant")}, ${cu("externalId")}) where ${cu("externalId")} is not null;
create unique index if not exists scim_users_user_idx on ${u} (${cu("tenant")}, ${cu("user")}) where ${cu("user")} is not null;
create index if not exists scim_users_email_idx on ${u} (${cu("email")}) where ${cu("user")} is null;
create index if not exists scim_users_account_idx on ${u} (${cu("user")}) where ${cu("user")} is not null;
${lockTable(u)}

create table if not exists ${g} (
  ${cg("id")} uuid primary key default gen_random_uuid(),
  ${cg("tenant")} ${id} not null,
  ${cg("displayName")} text not null check (length(${cg("displayName")}) between 1 and 256),
  ${cg("externalId")} text,
  ${cg("role")} text,
  ${cg("version")} integer not null default 1,
  ${cg("createdAt")} timestamptz not null default now()${has("scimGroups", "updatedAt") ? `,\n  ${cg("updatedAt")} timestamptz not null default now()` : ""}
);
create unique index if not exists scim_groups_display_name_idx on ${g} (${cg("tenant")}, lower(${cg("displayName")}));
create unique index if not exists scim_groups_external_id_idx on ${g} (${cg("tenant")}, ${cg("externalId")}) where ${cg("externalId")} is not null;
${lockTable(g)}

create table if not exists ${gm} (
  ${cm("group")} uuid not null references ${g} (${cg("id")}) on delete cascade,
  ${cm("member")} uuid not null references ${u} (${cu("id")}) on delete cascade,
  primary key (${cm("group")}, ${cm("member")})
);
create index if not exists scim_group_members_member_idx on ${gm} (${cm("member")});
${lockTable(gm)}${ownKey("scimMembers", "bsb_scim_group_members_key", `${cm("group")}, ${cm("member")}`)}

-- The role a SCIM group grants: groupRoles by name, else a group named
-- like an assignable role, else none.
create or replace function ${fn("scim_group_role")}(display_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    (select t.role from (${groupValues}) as t(name, role) where t.name = lower(scim_group_role.display_name)),
    case when lower(scim_group_role.display_name) = any (${assignable}) then lower(scim_group_role.display_name) end
  )
$$;

-- Ends a member's access to one organization: removes the membership, which
-- moves their authorization version (sessions with authzVersions) and cancels
-- their pending approval requests there (approvals), and with end_sessions
-- ends every session of the user (sessions). Returns whether a membership
-- went. Service role only.
create or replace function ${fn("deprovision_member")}(tenant ${id}, member uuid, end_sessions boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${id} := deprovision_member.tenant;
  v_user uuid := deprovision_member.member;
  v_found boolean;
begin
  delete from ${m} mm where mm.${mt} = v_tenant and mm.${mu} = v_user;
  v_found := found;
  if v_found then
    ${memberEvent("organization.member_removed")}
  end if;${
    sessions
      ? `
  if deprovision_member.end_sessions then
    perform better_supabase.end_sessions(v_user);
  end if;`
      : ""
  }
  return v_found;
end;
$$;

-- Brings one SCIM user's membership in line: deprovisioned when inactive,
-- else the highest role of its groups (roleOrder) or defaultRole. An owner's
-- role never changes; deactivating the only owner raises SCIM_SOLE_OWNER, so
-- the organization keeps one.
create or replace function ${fn("scim_sync_member")}(scim_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${u};
  v_tenant ${id};
  v_user uuid;
  v_current text;
  v_role text;
begin
  select * into v_row from ${u} x where x.${cu("id")} = scim_sync_member.scim_user;
  if v_row.${cu("user")} is null then
    return;
  end if;
  v_tenant := v_row.${cu("tenant")};
  v_user := v_row.${cu("user")};
  select ${roleName} into v_current from ${m} mm where mm.${mt} = v_tenant and mm.${mu} = v_user;
  if not v_row.${cu("active")} then
    if v_current is null then
      return;
    end if;
    if v_current = ${sqlString(roles.owner)} and not exists (
      select 1 from ${m} mm
      where mm.${mt} = v_tenant and mm.${mu} <> v_user and ${roleName} = ${sqlString(roles.owner)}
    ) then
      ${conflict("SCIM_SOLE_OWNER", "The user is the organization's only owner; transfer ownership before deprovisioning them")}
    end if;
    perform ${fn("deprovision_member")}(v_tenant, v_user);
    return;
  end if;
  if v_current = ${sqlString(roles.owner)} then
    return;
  end if;
  select coalesce((
    select ${asText("scimGroups", `sg.${cg("role")}`)} from ${gm} sm join ${g} sg on sg.${cg("id")} = sm.${cm("group")}
    where sm.${cm("member")} = v_row.${cu("id")} and sg.${cg("role")} is not null
    order by array_position(${assignable}, ${asText("scimGroups", `sg.${cg("role")}`)})
    limit 1
  ), ${sqlString(roles.fallback)}) into v_role;
  if v_current is null then
    insert into ${m} (${mt}, ${mu}, ${mr}) values (v_tenant, v_user, ${roleValue(ctx, "v_role", "v_tenant")});
    ${memberAddedRecord(ctx, { tenant: "v_tenant", user: "v_user", role: "v_role" })}
  elsif v_current is distinct from v_role then
    update ${m} mm set ${mr} = ${roleValue(ctx, "v_role", "v_tenant")} where mm.${mt} = v_tenant and mm.${mu} = v_user;
    ${memberEvent("organization.role_changed", ", 'role', v_role, 'previousRole', v_current")}
  end if;
end;
$$;

-- Claims a domain for the organization (needs the manage permission).
-- Returns it with the TXT record to publish; adding it again returns it.
create or replace function ${fn("create_organization_domain")}(tenant ${id}, domain text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${d};
  v_domain text := lower(trim(trailing '.' from trim(create_organization_domain.domain)));
begin
  if not ${can("create_organization_domain.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's domains")}
  end if;
  if not ${domainOk("v_domain")} then
    ${raise("Not a domain name: %", "22023", "SSO_DOMAIN_INVALID", "create_organization_domain.domain")}
  end if;
  insert into ${d} as x (${cd("tenant")}, ${cd("domain")}) values (create_organization_domain.tenant, v_domain)
  on conflict (${cd("tenant")}, ${cd("domain")}) do update set ${cd("domain")} = x.${cd("domain")}
  returning * into v_row;
  ${domainEvent("sso_domain.created", "auth.uid()")}
  return ${withRecord("v_row")};
end;
$$;

create or replace function ${fn("list_organization_domains")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER}) and not ${can("list_organization_domains.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's domains")}
  end if;
  return (
    select coalesce(jsonb_agg(${withRecord("x")} order by x.${cd("domain")}), '[]'::jsonb)
    from ${d} x where x.${cd("tenant")} = list_organization_domains.tenant
  );
end;
$$;

-- An organization's claimed domains as a keyset page, with the record to publish (ADR 1077). filters is { verified, enforceSso, autoJoinRole (each a value or a list), search, sort (domain, verifiedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_organization_domains")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_organization_domains.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(domainPage)}
begin
  if not (${SERVICE_CALLER}) and not ${can("page_organization_domains.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's domains")}
  end if;
  ${listBody(domainPage)}
end;
$$;

-- One domain with its record, for the service role or a manager.
create or replace function ${fn("organization_domain")}(id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${d};
begin
  select * into v_row from ${d} x where x.${cd("id")} = organization_domain.id;
  if v_row.${cd("id")} is null or not (${SERVICE_CALLER} or ${can(`v_row.${cd("tenant")}`)}) then
    return null;
  end if;
  return ${withRecord("v_row")};
end;
$$;

-- Auto-join role and SSO enforcement for a domain; enforcing needs it verified.
create or replace function ${fn("update_organization_domain")}(id uuid, auto_join_role text default null, enforce_sso boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${d};
begin
  select * into v_row from ${d} x where x.${cd("id")} = update_organization_domain.id for update;
  if v_row.${cd("id")} is null or not ${can(`v_row.${cd("tenant")}`)} then
    ${fail("SSO_DOMAIN_NOT_FOUND", "No domain you manage has this id", "P0002")}
  end if;
  if update_organization_domain.auto_join_role is not null and not (update_organization_domain.auto_join_role = any (${assignable})) then
    ${raise("Auto-join cannot assign role %", "22023", "SSO_ROLE_INVALID", "update_organization_domain.auto_join_role")}
  end if;
  if update_organization_domain.auto_join_role is not null
    and not (${SERVICE_CALLER})
    and not coalesce(better_supabase.can_assign(v_row.${cd("tenant")}, update_organization_domain.auto_join_role), false) then
    ${raise("You may not assign role %", "42501", "SSO_ROLE_FORBIDDEN", "update_organization_domain.auto_join_role")}
  end if;
  if (update_organization_domain.enforce_sso or update_organization_domain.auto_join_role is not null) and v_row.${cd("verifiedAt")} is null then
    ${fail("SSO_DOMAIN_NOT_VERIFIED", "Verify the domain first", "22023")}
  end if;
  update ${d} x set ${cd("autoJoinRole")} = ${ctx.cast("domains", "autoJoinRole", "update_organization_domain.auto_join_role")}, ${cd("enforceSso")} = update_organization_domain.enforce_sso
  where x.${cd("id")} = v_row.${cd("id")}
  returning * into v_row;
  ${domainEvent("sso_domain.updated", "auth.uid()")}
  return ${withRecord("v_row")};
end;
$$;

create or replace function ${fn("delete_organization_domain")}(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${d};
begin
  select * into v_row from ${d} x where x.${cd("id")} = delete_organization_domain.id;
  if v_row.${cd("id")} is null or not (${SERVICE_CALLER} or ${can(`v_row.${cd("tenant")}`)}) then
    return false;
  end if;
  if exists (select 1 from ${p} sp where sp.${cp("tenant")} = v_row.${cd("tenant")} and v_row.${cd("domain")} = any (sp.${cp("domains")})) then
    ${fail("SSO_DOMAIN_IN_USE", "An SSO provider uses this domain; remove it first", "23503")}
  end if;
  delete from ${d} x where x.${cd("id")} = v_row.${cd("id")};
  ${domainEvent("sso_domain.deleted", "auth.uid()")}
  return true;
end;
$$;

-- Marks a domain verified once the app has found its TXT record (service
-- role). \`actor\`, when set, must hold the manage permission.
create or replace function ${fn("verify_organization_domain")}(id uuid, actor uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${d};
begin
  ${serviceOnly("verifies domains")}
  select * into v_row from ${d} x where x.${cd("id")} = verify_organization_domain.id for update;
  if v_row.${cd("id")} is null or not ${actorCan(`v_row.${cd("tenant")}`, "verify_organization_domain.actor")} then
    ${fail("SSO_DOMAIN_NOT_FOUND", "No domain you manage has this id", "P0002")}
  end if;
  if v_row.${cd("verifiedAt")} is not null then
    return ${withRecord("v_row")};
  end if;
  if exists (select 1 from ${d} x where x.${cd("domain")} = v_row.${cd("domain")} and x.${cd("verifiedAt")} is not null) then
    ${raise("Another organization has verified %", "23505", "SSO_DOMAIN_TAKEN", `v_row.${cd("domain")}`)}
  end if;
  update ${d} x set ${cd("verifiedAt")} = now() where x.${cd("id")} = v_row.${cd("id")} returning * into v_row;
  ${domainEvent("sso_domain.verified", "verify_organization_domain.actor")}
  return ${withRecord("v_row")};
end;
$$;

-- Checks that \`actor\` may register a provider for these domains: all
-- verified and owned by the tenant (service role).
create or replace function ${fn("check_sso_provider")}(tenant ${id}, domains text[], actor uuid default null)
returns void
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  ${serviceOnly("registers SSO providers")}
  if not ${actorCan("check_sso_provider.tenant", "check_sso_provider.actor")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  if cardinality(check_sso_provider.domains) = 0 or exists (
    select 1 from unnest(check_sso_provider.domains) as w(domain)
    where not exists (
      select 1 from ${d} x where x.${cd("tenant")} = check_sso_provider.tenant and x.${cd("domain")} = lower(w.domain) and x.${cd("verifiedAt")} is not null
    )
  ) then
    ${fail("SSO_DOMAIN_NOT_VERIFIED", "Every SSO domain must be a verified domain of the organization", "22023")}
  end if;
end;
$$;

-- Records a provider created in Supabase Auth (service role).
create or replace function ${fn("register_sso_provider")}(tenant ${id}, provider uuid, domains text[], metadata_url text default null, actor uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${p};
begin
  perform ${fn("check_sso_provider")}(register_sso_provider.tenant, register_sso_provider.domains, register_sso_provider.actor);
  insert into ${p} as x (${providerColumns})
  values (${providerValues},
    (select array_agg(distinct lower(w.domain) order by lower(w.domain)) from unnest(register_sso_provider.domains) as w(domain)))
  on conflict (${cp("id")}) do update set ${providerSet}
  where x.${cp("tenant")} = excluded.${cp("tenant")}
  returning * into v_row;
  if v_row.${cp("id")} is null then
    ${fail("SSO_FORBIDDEN", "The provider belongs to another organization")}
  end if;
  ${providerEvent("sso_provider.registered", "register_sso_provider.actor")}
  return ${providerJson("v_row")};
end;
$$;

-- One provider (service role), or null; \`actor\`, when set, must hold the
-- manage permission in its organization.
create or replace function ${fn("sso_provider")}(provider uuid, actor uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row ${p};
begin
  ${serviceOnly("registers SSO providers")}
  select * into v_row from ${p} x where x.${cp("id")} = sso_provider.provider;
  if v_row.${cp("id")} is null then
    return null;
  end if;
  if not ${actorCan(`v_row.${cp("tenant")}`, "sso_provider.actor")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  return ${providerJson("v_row")};
end;
$$;

-- Forgets a provider (service role). Returns it, or null.
create or replace function ${fn("unregister_sso_provider")}(provider uuid, actor uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row ${p};
begin
  ${serviceOnly("registers SSO providers")}
  select * into v_row from ${p} x where x.${cp("id")} = unregister_sso_provider.provider;
  if v_row.${cp("id")} is null then
    return null;
  end if;
  if not ${actorCan(`v_row.${cp("tenant")}`, "unregister_sso_provider.actor")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  delete from ${p} x where x.${cp("id")} = v_row.${cp("id")};
  ${providerEvent("sso_provider.unregistered", "unregister_sso_provider.actor")}
  return ${providerJson("v_row")};
end;
$$;

create or replace function ${fn("list_sso_providers")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER}) and not ${can("list_sso_providers.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  return (
    select coalesce(jsonb_agg(${providerJson("x", "x.*")} order by x.${cp("createdAt")}), '[]'::jsonb)
    from ${p} x where x.${cp("tenant")} = list_sso_providers.tenant
  );
end;
$$;

-- An organization's SSO providers as a keyset page, oldest first (ADR 1077). filters is { type (a value or a list), sort (createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_sso_providers")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_sso_providers.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(providerPage)}
begin
  if not (${SERVICE_CALLER}) and not ${can("page_sso_providers.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  ${listBody(providerPage)}
end;
$$;

-- The SSO provider for an email address, for the sign-in page: null unless
-- its domain is verified and has a provider.
create or replace function ${fn("sso_domain_for")}(email text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'domain', x.${cd("domain")},
    'organizationId', x.${cd("tenant")}::text,
    'providerId', sp.${cp("id")},
    'enforceSso', x.${cd("enforceSso")}
  )
  from ${d} x
  join ${p} sp on sp.${cp("tenant")} = x.${cd("tenant")} and x.${cd("domain")} = any (sp.${cp("domains")})
  where x.${cd("verifiedAt")} is not null
    and x.${cd("domain")} = ${emailDomain("sso_domain_for.email")}
  limit 1
$$;

-- Call from the custom access token hook. Returns the event unchanged, or
-- an error when the user's email domain enforces SSO and the session did
-- not sign in through one of that organization's SAML providers (the amr
-- entry's provider, or the user's sso:<provider id> identity):
--   result := better_supabase.sso_access_token_check(event);
--   if result ? 'error' then return result; end if;
create or replace function ${fn("sso_access_token_check")}(event jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := nullif(sso_access_token_check.event ->> 'user_id', '')::uuid;
  v_email text;
  v_tenant ${id};
begin
  select au.email into v_email from auth.users au where au.id = v_user;
  if v_email is null then
    return sso_access_token_check.event;
  end if;
  select x.${cd("tenant")} into v_tenant from ${d} x
  where x.${cd("verifiedAt")} is not null and x.${cd("enforceSso")} and x.${cd("domain")} = ${emailDomain("v_email")}
  limit 1;
  if v_tenant is null then
    return sso_access_token_check.event;
  end if;
  if exists (
      select 1 from jsonb_array_elements(coalesce(sso_access_token_check.event -> 'claims' -> 'amr', '[]'::jsonb)) a(entry)
      where a.entry ->> 'method' = 'sso/saml'
        and ('sso:' || (a.entry ->> 'provider')) in ${providerKeys("v_tenant")}
    )
    or (sso_access_token_check.event ->> 'authentication_method' = 'sso/saml' and exists (
      select 1 from auth.identities i
      where i.user_id = v_user and i.provider in ${providerKeys("v_tenant")}
    )) then
    return sso_access_token_check.event;
  end if;
  return jsonb_build_object('error', jsonb_build_object(
    'http_code', 403,
    'message', 'Sign in with your organization''s single sign-on'
  ));
end;
$$;

-- On a new SAML identity (provider sso:<id>) of a provider registered here:
-- links a waiting SCIM user of the provider's organization, by externalId
-- (the NameID) first and else by email at a verified domain, then adds the
-- user to that organization when the email's domain auto-joins. Accounts
-- from another identity provider, or with a password, never link or join.
-- A failure warns instead of aborting the sign-in.
create or replace function ${fn("sso_on_auth_user")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scim uuid;
  v_role text;
  v_provider uuid;
  v_tenant ${id};
  v_user uuid := new.user_id;
  v_email text;
begin
  if tg_table_name <> 'identities' then
    return new;
  end if;
  if new.provider !~ '^sso:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return new;
  end if;
  v_provider := substr(new.provider, 5)::uuid;
  select sp.${cp("tenant")} into v_tenant from ${p} sp where sp.${cp("id")} = v_provider;
  if v_tenant is null then
    return new;
  end if;
  select lower(au.email) into v_email from auth.users au where au.id = v_user;
  begin
    if not exists (select 1 from ${u} y where y.${cu("tenant")} = v_tenant and y.${cu("user")} = v_user) then
      select x.${cu("id")} into v_scim from ${u} x
      where x.${cu("tenant")} = v_tenant and x.${cu("user")} is null
        and ((x.${cu("externalId")} is not null and x.${cu("externalId")} = new.provider_id)
          or (v_email is not null and x.${cu("email")} = v_email and ${verifiedFor("v_tenant", "v_email")}))
      order by (x.${cu("externalId")} is not distinct from new.provider_id) desc, x.${cu("createdAt")}
      limit 1
      for update;
      if v_scim is not null then
        update ${u} x set ${cu("user")} = v_user where x.${cu("id")} = v_scim;
        perform ${fn("scim_sync_member")}(v_scim);
      end if;
    end if;
    if v_email is not null
      and not exists (select 1 from ${u} y where y.${cu("tenant")} = v_tenant and y.${cu("user")} = v_user)
      and not exists (select 1 from ${m} mm where mm.${mt} = v_tenant and mm.${mu} = v_user) then
      select ${asText("domains", `x.${cd("autoJoinRole")}`)} into v_role from ${d} x
      where x.${cd("tenant")} = v_tenant and x.${cd("verifiedAt")} is not null and x.${cd("autoJoinRole")} is not null
        and x.${cd("domain")} = ${emailDomain("v_email")};
      if v_role is not null then
        insert into ${m} (${mt}, ${mu}, ${mr}) values (v_tenant, v_user, ${roleValue(ctx, "v_role", "v_tenant")});
        ${memberAddedRecord(ctx, { tenant: "v_tenant", user: "v_user", role: "v_role" })}
      end if;
    end if;
  exception when others then
    raise warning 'SSO membership for user % failed: % (SQLSTATE %)', v_user, sqlerrm, sqlstate;
  end;
  return new;
end;
$$;
drop trigger if exists ${ctx.trigger("sso_auth_user")} on auth.users;
drop trigger if exists ${ctx.trigger("sso_auth_identity")} on auth.identities;
create trigger ${ctx.trigger("sso_auth_identity")} after insert on auth.identities
  for each row execute function ${fn("sso_on_auth_user")}();

${scimSql(names)}
revoke execute on function ${fn("scim_group_role")}(text) from public, anon, authenticated;
revoke execute on function ${fn("scim_sync_member")}(uuid) from public, anon, authenticated;
revoke execute on function ${fn("deprovision_member")}(${id}, uuid, boolean) from public, anon, authenticated;
revoke execute on function ${fn("sso_on_auth_user")}() from public, anon, authenticated;
revoke execute on function ${fn("create_organization_domain")}(${id}, text) from public, anon;
revoke execute on function ${fn("list_organization_domains")}(${id}) from public, anon;
revoke execute on function ${fn("organization_domain")}(uuid) from public, anon;
revoke execute on function ${fn("update_organization_domain")}(uuid, text, boolean) from public, anon;
revoke execute on function ${fn("delete_organization_domain")}(uuid) from public, anon;
revoke execute on function ${fn("verify_organization_domain")}(uuid, uuid) from public, anon, authenticated;
revoke execute on function ${fn("check_sso_provider")}(${id}, text[], uuid) from public, anon, authenticated;
revoke execute on function ${fn("register_sso_provider")}(${id}, uuid, text[], text, uuid) from public, anon, authenticated;
revoke execute on function ${fn("sso_provider")}(uuid, uuid) from public, anon, authenticated;
revoke execute on function ${fn("unregister_sso_provider")}(uuid, uuid) from public, anon, authenticated;
revoke execute on function ${fn("list_sso_providers")}(${id}) from public, anon;
revoke execute on function ${fn("page_organization_domains")}(${id}, jsonb) from public, anon;
revoke execute on function ${fn("page_sso_providers")}(${id}, jsonb) from public, anon;
revoke execute on function ${fn("sso_domain_for")}(text) from public;
revoke execute on function ${fn("sso_access_token_check")}(jsonb) from public, anon, authenticated;
revoke execute on function ${fn("scim_list_users")}(${id}) from public, anon, authenticated;
revoke execute on function ${fn("scim_get_user")}(${id}, uuid) from public, anon, authenticated;
revoke execute on function ${fn("scim_save_user")}(${id}, uuid, jsonb, integer) from public, anon, authenticated;
revoke execute on function ${fn("scim_delete_user")}(${id}, uuid) from public, anon, authenticated;
revoke execute on function ${fn("scim_list_groups")}(${id}) from public, anon, authenticated;
revoke execute on function ${fn("scim_get_group")}(${id}, uuid) from public, anon, authenticated;
revoke execute on function ${fn("scim_save_group")}(${id}, uuid, jsonb, integer) from public, anon, authenticated;
revoke execute on function ${fn("scim_delete_group")}(${id}, uuid) from public, anon, authenticated;
grant execute on function ${fn("scim_group_role")}(text) to service_role;
grant execute on function ${fn("scim_sync_member")}(uuid) to service_role;
grant execute on function ${fn("deprovision_member")}(${id}, uuid, boolean) to service_role;
grant execute on function ${fn("create_organization_domain")}(${id}, text) to authenticated, service_role;
grant execute on function ${fn("list_organization_domains")}(${id}) to authenticated, service_role;
grant execute on function ${fn("organization_domain")}(uuid) to authenticated, service_role;
grant execute on function ${fn("update_organization_domain")}(uuid, text, boolean) to authenticated, service_role;
grant execute on function ${fn("delete_organization_domain")}(uuid) to authenticated, service_role;
grant execute on function ${fn("verify_organization_domain")}(uuid, uuid) to service_role;
grant execute on function ${fn("check_sso_provider")}(${id}, text[], uuid) to service_role;
grant execute on function ${fn("register_sso_provider")}(${id}, uuid, text[], text, uuid) to service_role;
grant execute on function ${fn("sso_provider")}(uuid, uuid) to service_role;
grant execute on function ${fn("unregister_sso_provider")}(uuid, uuid) to service_role;
grant execute on function ${fn("list_sso_providers")}(${id}) to authenticated, service_role;
grant execute on function ${fn("page_organization_domains")}(${id}, jsonb) to authenticated, service_role;
grant execute on function ${fn("page_sso_providers")}(${id}, jsonb) to authenticated, service_role;
grant execute on function ${fn("sso_domain_for")}(text) to anon, authenticated, service_role;
grant execute on function ${fn("sso_access_token_check")}(jsonb) to service_role, supabase_auth_admin;
grant execute on function ${fn("scim_list_users")}(${id}) to service_role;
grant execute on function ${fn("scim_get_user")}(${id}, uuid) to service_role;
grant execute on function ${fn("scim_save_user")}(${id}, uuid, jsonb, integer) to service_role;
grant execute on function ${fn("scim_delete_user")}(${id}, uuid) to service_role;
grant execute on function ${fn("scim_list_groups")}(${id}) to service_role;
grant execute on function ${fn("scim_get_group")}(${id}, uuid) to service_role;
grant execute on function ${fn("scim_save_group")}(${id}, uuid, jsonb, integer) to service_role;
grant execute on function ${fn("scim_delete_group")}(${id}, uuid) to service_role;${ctx.flag("syncLog", false) ? `\n\n${scimSyncLogSql(ctx, serviceOnly)}` : ""}`;
}

export const SSO: BlockSqlDefinition = {
  name: "sso",
  scopes: ["tenant"],
  title: "SSO and SCIM",
  description:
    "Verified email domains with auto-join and SSO enforcement, SAML providers per organization registered with Supabase Auth, and SCIM 2.0 users and groups that provision memberships and map groups to roles.",
  requires: ["memberships", "permissions"],
  integrates: ["organizations", "data-lifecycle", "sessions"],
  providerFunctions: ["idsWithFor"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  upgrades: [
    {
      from: 2,
      description:
        "SCIM linking and auto-join follow SAML identities (auth.identities provider sso:<provider id> of the organization's providers) instead of confirmed emails, so the trigger moves from auth.users to auth.identities. Drops the old auth.users trigger, which a schema diff never plans.",
      sql: (ctx) =>
        `drop trigger if exists ${ctx.trigger("sso_auth_user")} on auth.users;`,
    },
  ],
  contract,
  build,
};
