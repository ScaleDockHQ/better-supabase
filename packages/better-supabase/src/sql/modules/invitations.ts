import type { OrganizationsEvents } from "../../blocks/organizations/events.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { InviteTable } from "./invitations-tables.ts";

import { sqlString } from "../../core/template.ts";
import { createTrigger } from "../emit/trigger.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  endedSessionCheck,
  extraFieldsArg,
  memberAddedRecord,
  organizationMissing,
  revokeTable,
  schemaPreamble,
  SERVICE_CALLER,
  writeExtraColumns,
} from "../shared.ts";
import { inviterRemovedSql } from "./invitations-inviter.ts";
import {
  defaultRole,
  onAcceptColumns,
  onAcceptGrant,
  onAcceptInvite,
  onAcceptParam,
} from "./invitations-on-accept.ts";
import {
  invitePlatform,
  platformAssignment,
  platformRoleScope,
  tenantRole,
} from "./invitations-roles.ts";
import {
  invitationExtra,
  inviteJson,
  myInvitations,
  organizationJson,
  resendInvitations,
  updateInvitation,
} from "./invitations-rows.ts";
import { inviteWithinSeats } from "./invitations-seats.ts";
import {
  PLATFORM_COLUMNS,
  openFilter,
  optionalCol,
  platformTable,
  raise,
  sharesTable,
  statusOf,
  tenantTable,
  tokenHash,
} from "./invitations-tables.ts";
import { roleThrough } from "./memberships.ts";
import { assignableRole, roleValue } from "./organizations-roles.ts";
import {
  accessModel,
  OPERATIONS,
  modulePermission,
  roleNames,
  tenantScope,
} from "./permissions-model.ts";
import { hasCanAssignAs, providerForUser } from "./permissions.ts";

const EVENTS: BlockSqlEvents<OrganizationsEvents> = {
  "invitation.created": {
    subject: "invitations",
    payload: ["invitationId", "organizationId", "email", "role"],
  },
  "invitation.resent": {
    subject: "invitations",
    payload: ["invitationId", "organizationId", "email"],
  },
  "invitation.updated": {
    subject: "invitations",
    payload: ["invitationId", "organizationId", "email", "role"],
  },
  "invitation.revoked": {
    subject: "invitations",
    payload: ["invitationId", "organizationId"],
  },
  "invitation.declined": {
    subject: "invitations",
    payload: ["invitationId", "organizationId"],
  },
  "invitation.accepted": {
    subject: "invitations",
    payload: ["invitationId", "organizationId", "email", "role"],
  },
  "organization.member_added": {
    subject: "organizations",
    payload: ["organizationId", "userId", "role"],
  },
};

const NAMES: BlockSqlNames = {
  events: EVENTS,
  options: [
    "maxValidFor",
    "platformRoles",
    "prefill",
    "previewColumns",
    "requireConfirmedEmail",
    "tokenBytes",
    "tokenStorage",
    "validFor",
    "defaultRole",
    "onAccept",
  ],
  tables: {
    invitations: {
      name: "invitations",
      app: {},
      lifecycle: { tenant: "tenant", omit: ["tokenHash"] },
      columns: { ...PLATFORM_COLUMNS, tenant: "tenant_id", prefill: "prefill" },
      optional: [
        "invitedBy",
        "createdAt",
        "updatedAt",
        "acceptedBy",
        "declinedAt",
        "revokedAt",
        "prefill",
      ],
    },
    platformInvitations: {
      name: "platform_invitations",
      columns: PLATFORM_COLUMNS,
      optional: [
        "invitedBy",
        "createdAt",
        "updatedAt",
        "acceptedBy",
        "declinedAt",
        "revokedAt",
      ],
      optionalTable: true,
      app: { onlyWhenMapped: true },
    },
  },
  hooks: [
    "before_invitation_create",
    "after_invitation_accept",
    "invitation_preview_extra",
  ],
};

function tenantTableSql(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const c = (logical: string) => t.col(logical);

  if (!ctx.manages) {
    return `
-- Adopted: ${t.table} belongs to the app (blocks.invitations.tables.invitations).
`;
  }

  const col = (logical: string, type: string): readonly string[] =>
    t.has(logical) ? [`  ${c(logical)} ${type}`] : [];

  const roleCheck: readonly string[] =
    accessModel(ctx) === "roles" && !roleThrough(ctx.of("memberships"))
      ? [
          `  constraint invitations_role_check check (${c("role")} in (${roleNames(ctx).map(sqlString).join(", ")}))`,
        ]
      : [];

  const columns: readonly string[] = [
    `  ${c("id")} uuid primary key default gen_random_uuid()`,
    `  ${c("tenant")} ${ctx.idType} not null`,
    `  ${c("email")} text not null`,
    `  ${c("role")} text not null`,
    `  ${c("tokenHash")} text not null unique`,
    `  ${c("expiresAt")} timestamptz not null`,
    `  ${c("acceptedAt")} timestamptz`,
    ...col("invitedBy", "uuid references auth.users (id) on delete set null"),
    ...col("createdAt", "timestamptz not null default now()"),
    ...col("updatedAt", "timestamptz not null default now()"),
    ...col("acceptedBy", "uuid references auth.users (id) on delete set null"),
    ...col("declinedAt", "timestamptz"),
    ...col("revokedAt", "timestamptz"),
    ...col("prefill", "jsonb not null default '{}'"),
    ...roleCheck,
  ];

  const where = openFilter(t, t.table).replaceAll(`${t.table}.`, "");

  const updatedAtTrigger = t.has("updatedAt")
    ? `${createTrigger({
        name: "bsb_updated_at",
        timing: "before",
        events: ["update"],
        table: t.table,
        fn: "better_supabase.set_updated_at",
        args: [sqlString(c("updatedAt").replaceAll('"', ""))],
      })}\n`
    : "";

  const add = (logical: string, type: string): string =>
    ctx.rerunnable && t.has(logical)
      ? `alter table ${t.table} add column if not exists ${c(logical)} ${type};\n`
      : "";

  const rerunnableUpgrade = ctx.rerunnable
    ? `${add("invitedBy", "uuid references auth.users (id) on delete set null")}${add("createdAt", "timestamptz not null default now()")}${add("updatedAt", "timestamptz not null default now()")}${add("acceptedBy", "uuid references auth.users (id) on delete set null")}${add("declinedAt", "timestamptz")}${add("revokedAt", "timestamptz")}${add("prefill", "jsonb not null default '{}'")}`
    : "";

  return `
create table if not exists ${t.table} (
${columns.join(",\n")}
);
${rerunnableUpgrade}${onAcceptColumns(ctx, t)}create unique index if not exists invitations_open_email_idx
  on ${t.table} (${c("tenant")}, lower(${c("email")})) where ${where};
${t.has("createdAt") ? `create index if not exists invitations_tenant_created_idx on ${t.table} (${c("tenant")}, ${c("createdAt")});\n` : `create index if not exists invitations_tenant_idx on ${t.table} (${c("tenant")});\n`}${updatedAtTrigger}${t.has("invitedBy") ? `create index if not exists invitations_invited_by_idx on ${t.table} (${c("invitedBy")});\n` : ""}${t.has("acceptedBy") ? `create index if not exists invitations_accepted_by_idx on ${t.table} (${c("acceptedBy")});\n` : ""}
${inviterRemovedSql(ctx, t, "invitation")}alter table ${t.table} enable row level security;
${revokeTable(t.table)}
grant select on ${t.table} to authenticated;
grant all on ${t.table} to service_role;

-- PL/pgSQL resolves tenant_ids_with when it runs, so this file installs
-- before the access module's.
create or replace function ${ctx.fn("invitation_tenant_ids")}()
returns setof ${ctx.idType}
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return query select ${ctx.scope.ids(modulePermission(ctx, "read", OPERATIONS["invitations.read"]))};
end;
$$;
revoke execute on function ${ctx.fn("invitation_tenant_ids")}() from public, anon;
grant execute on function ${ctx.fn("invitation_tenant_ids")}() to authenticated, service_role;
${sharesTable(ctx) ? "" : `${renderPolicy(makePolicy({ table: t.table, name: "bsb_invitations_read", command: "select", roles: ["authenticated"], using: `${c("tenant")} in (select ${ctx.fn("invitation_tenant_ids")}())` }), { target: t.table })}\n`}`;
}

function platformTableSql(ctx: BlockSqlContext): string {
  const p = platformTable(ctx);

  if (!p || !ctx.manages) {
    return "";
  }

  const c = (logical: string) => p.col(logical);

  const col = (logical: string, type: string): readonly string[] =>
    p.has(logical) ? [`  ${c(logical)} ${type}`] : [];

  const columns: readonly string[] = [
    `  ${c("id")} uuid primary key default gen_random_uuid()`,
    `  ${c("email")} text not null`,
    `  ${c("role")} text not null`,
    `  ${c("tokenHash")} text not null unique`,
    `  ${c("expiresAt")} timestamptz not null`,
    `  ${c("acceptedAt")} timestamptz`,
    ...col("invitedBy", "uuid references auth.users (id) on delete set null"),
    ...col("createdAt", "timestamptz not null default now()"),
    ...col("updatedAt", "timestamptz not null default now()"),
    ...col("acceptedBy", "uuid references auth.users (id) on delete set null"),
    ...col("declinedAt", "timestamptz"),
    ...col("revokedAt", "timestamptz"),
  ];

  const where = `${openFilter(p, p.table)}${p.only(p.table)}`.replaceAll(
    `${p.table}.`,
    "",
  );

  const openEmailIndex = sharesTable(ctx)
    ? "create unique index if not exists invitations_platform_open_email_idx"
    : "create unique index if not exists platform_invitations_open_email_idx";

  const updatedAtTrigger = p.has("updatedAt")
    ? `${createTrigger({
        name: "bsb_updated_at",
        timing: "before",
        events: ["update"],
        table: p.table,
        fn: "better_supabase.set_updated_at",
        args: [sqlString(c("updatedAt").replaceAll('"', ""))],
      })}\n`
    : "";

  const add = (logical: string, type: string): string =>
    ctx.rerunnable && p.has(logical)
      ? `alter table ${p.table} add column if not exists ${c(logical)} ${type};\n`
      : "";

  const rerunnableUpgrade = ctx.rerunnable
    ? `${add("invitedBy", "uuid references auth.users (id) on delete set null")}${add("createdAt", "timestamptz not null default now()")}${add("updatedAt", "timestamptz not null default now()")}${add("acceptedBy", "uuid references auth.users (id) on delete set null")}${add("declinedAt", "timestamptz")}${add("revokedAt", "timestamptz")}`
    : "";

  return `
-- Invitations to a platform role (the catalog model's platform assignments).
create table if not exists ${p.table} (
${columns.join(",\n")}
);
${rerunnableUpgrade}${openEmailIndex}
  on ${p.table} (lower(${c("email")})) where ${where};
${updatedAtTrigger}${p.has("invitedBy") ? `create index if not exists platform_invitations_invited_by_idx on ${p.table} (${c("invitedBy")});\n` : ""}${p.has("acceptedBy") ? `create index if not exists platform_invitations_accepted_by_idx on ${p.table} (${c("acceptedBy")});\n` : ""}
${sharesTable(ctx) ? "" : inviterRemovedSql(ctx, p, "platform_invitation")}alter table ${p.table} enable row level security;
${revokeTable(p.table)}
grant select on ${p.table} to authenticated;
grant all on ${p.table} to service_role;
create or replace function ${ctx.fn("platform_invitations_readable")}()
returns boolean
language plpgsql
stable
set search_path = ''
as $$
begin
  return ${ctx.scope.platform(invitePlatform(ctx))};
end;
$$;
revoke execute on function ${ctx.fn("platform_invitations_readable")}() from public, anon;
grant execute on function ${ctx.fn("platform_invitations_readable")}() to authenticated, service_role;
${platformReadPolicy(ctx, p)}`;
}

/**
 * Platform invitations' select policy. In a table shared with tenant
 * invitations it joins theirs, so the table keeps one permissive select
 * policy.
 */
function platformReadPolicy(ctx: BlockSqlContext, p: InviteTable): string {
  const readable = `(select ${ctx.fn("platform_invitations_readable")}())`;

  if (!sharesTable(ctx)) {
    return `${renderPolicy(makePolicy({ table: p.table, name: "bsb_platform_invitations_read", command: "select", roles: ["authenticated"], using: readable }), { target: p.table })}
`;
  }

  return `-- Tenant and platform invitations share ${p.table}, so one policy reads both.
${renderPolicy(makePolicy({ table: p.table, name: "bsb_invitations_read", command: "select", roles: ["authenticated"], using: `${tenantTable(ctx).col("tenant")} in (select ${ctx.fn("invitation_tenant_ids")}()) or ${readable}` }), { target: p.table })}
`;
}

/**
 * Raises unless `valid_for` is positive and at most
 * `blocks.invitations.options.maxValidFor`.
 */
function validity(ctx: BlockSqlContext): string {
  const max = sqlString(ctx.text("maxValidFor", "30 days"));

  return `if valid_for is null or valid_for <= interval '0' or valid_for > ${max}::interval then
    ${raise("INVITATION_VALIDITY", "An invitation is valid for at most %", max)}
  end if;`;
}

function platformInvite(
  ctx: BlockSqlContext,
  p: InviteTable | undefined,
): string {
  const fail = raise;

  if (!p) {
    return fail(
      "INVITATION_SCOPE_UNSUPPORTED",
      "Platform invitations need platform roles: blocks.permissions.model 'catalog' with platform assignments, or blocks.invitations.options.platformRoles under 'provider'",
    );
  }

  const c = (logical: string) => p.col(logical);
  const assignment = platformAssignment(ctx);
  const role = assignment.value("invitee_role");
  const ceiling = assignment.canAssign("auth.uid()", `(${role})`);

  const columns: (readonly [string, string])[] = [
    ["email", "lower(btrim(invitee_email))"],
    ["role", role],
    ["tokenHash", tokenHash(ctx, "token")],
    ["invitedBy", "auth.uid()"],
    ["expiresAt", "now() + valid_for"],
    ["prefill", "coalesce(prefill, '{}')"],
  ];

  const present = columns.filter(([logical]) => p.has(logical));
  const open = openFilter(p, "i");

  return `if not service and not ${ctx.scope.platform(invitePlatform(ctx))} then
      ${fail("INVITATION_FORBIDDEN", "Not allowed to invite platform users")}
    end if;
    if ${role} is null then
      ${fail("INVITATION_ROLE_UNKNOWN", "Unknown platform role %", "invitee_role")}
    end if;
    ${
      ceiling
        ? `if not service and not ${ceiling} then
      ${fail("INVITATION_ROLE_FORBIDDEN", "That role is above your own")}
    end if;`
        : "-- No platform role ceiling: holding the invite permission is enough."
    }
    ${ctx.hook("before_invitation_create", [
      [ctx.idType, "tenant"],
      ["text", "invitee_email"],
      ["text", "invitee_role"],
    ])}
    delete from ${p.table} i
    where lower(i.${c("email")}) = lower(btrim(invitee_email))${open ? ` and ${open}` : ""}${p.only("i")};
    insert into ${p.table} (${present.map(([logical]) => c(logical)).join(", ")})
    values (${present.map(([, value]) => value).join(", ")})
    returning * into platform_created;
    ${ctx.record({ type: "invitation.created", payload: `jsonb_build_object('invitationId', platform_created.${c("id")}, 'organizationId', null, 'email', platform_created.${c("email")}, 'role', platform_created.${c("role")})`, subject: `'invitations/' || platform_created.${c("id")}::text`, audit: { category: "membership", targetType: "invitation", recordId: `platform_created.${c("id")}::text` } })}
    return ${inviteJson(ctx, p, "platform_created", "token", null)};`;
}

function invite(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const p = platformTable(ctx);
  const c = (logical: string) => t.col(logical);
  const id = ctx.idType;
  const fail = raise;
  const tenantMembers = ctx.of("memberships");
  const m = tenantMembers.table("memberships");
  const mt = tenantMembers.col("memberships", "tenant");
  const mu = tenantMembers.col("memberships", "user");
  const bytes = ctx.number("tokenBytes", 24);
  const validFor = sqlString(ctx.text("validFor", "7 days"));
  const { stored, unknownRole } = tenantRole(ctx);

  const columns: (readonly [string, string])[] = [
    ["tenant", "tenant"],
    ["email", "lower(btrim(invitee_email))"],
    ["role", stored],
    ["tokenHash", tokenHash(ctx, "token")],
    ["invitedBy", "auth.uid()"],
    ["expiresAt", "now() + valid_for"],
    ["prefill", "coalesce(prefill, '{}')"],
  ];

  const present = columns.filter(([logical]) => t.has(logical));
  const open = openFilter(t, "i");
  const pOpen = p ? openFilter(p, "i") : "";
  const pc = (logical: string) => p!.col(logical);

  const platformResend = p
    ? `
    update ${p.table} i
    set ${pc("tokenHash")} = ${tokenHash(ctx, "token")},
      ${pc("expiresAt")} = now() + valid_for
    where i.${pc("id")} = invitation_id${pOpen ? ` and ${pOpen}` : ""}${p.only("i")}
      and (${SERVICE_CALLER} or ${ctx.scope.platform(invitePlatform(ctx))})
    returning * into platform_updated;
    if platform_updated.${pc("id")} is not null then
      ${ctx.record({ type: "invitation.resent", payload: `jsonb_build_object('invitationId', platform_updated.${pc("id")}, 'organizationId', null, 'email', platform_updated.${pc("email")})`, subject: `'invitations/' || platform_updated.${pc("id")}::text`, audit: { category: "membership", targetType: "invitation", recordId: `platform_updated.${pc("id")}::text` } })}
      return ${inviteJson(ctx, p, "platform_updated", "token", null)};
    end if;`
    : "";

  return `
-- Invites email to tenant (null: a platform invitation) with role, a catalog
-- role id or key under blocks.permissions.model 'catalog'. Returns the invitation
-- and its token; only the token's hash is stored. An open invitation for
-- the same email is replaced.
${[
  ...new Set([
    extraFieldsArg(t.extras).drop(
      ctx.fn("invite_member"),
      `${id}, text, text, interval, jsonb`,
    ),
    `drop function if exists ${ctx.fn("invite_member")}(${id}, text, text, interval, jsonb${extraFieldsArg(t.extras).type}, jsonb);`,
  ]),
].join("\n")}
create or replace function ${ctx.fn("invite_member")}(
  tenant ${id},
  invitee_email text,
  invitee_role text,
  valid_for interval default ${validFor},
  prefill jsonb default '{}'${extraFieldsArg(t.extras).param}${onAcceptParam(ctx).param}
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  service boolean := ${SERVICE_CALLER};
  token text := encode(extensions.gen_random_bytes(${String(bytes)}), 'hex');
  created ${t.table};${p ? `\n  platform_created ${p.table};` : ""}
begin${endedSessionCheck(ctx)}
  ${validity(ctx)}
  if tenant is null then
    ${platformInvite(ctx, p)}
  end if;
  invitee_role := coalesce(invitee_role, ${sqlString(defaultRole(ctx))});
  if not service and not coalesce(better_supabase.member_can(auth.uid(), tenant, ${ctx.permission("invite", OPERATIONS["invitations.invite"])}), false) then
    ${fail("INVITATION_FORBIDDEN", "Not allowed to invite members")}
  end if;
  if better_supabase.tenant_disabled(tenant) or ${organizationMissing(ctx, "tenant")} then
    ${fail("INVITATION_INVALID", "The organization is not active")}
  end if;
  if ${unknownRole} then
    ${fail("INVITATION_ROLE_UNKNOWN", "Unknown role %", "invitee_role")}
  end if;
  if not service and not better_supabase.can_assign(tenant, ${assignableRole(ctx, `(${stored})`)}) then
    ${fail("INVITATION_ROLE_FORBIDDEN", "That role is above your own")}
  end if;
  if exists (
    select 1 from ${m} m join auth.users u on u.id = m.${mu}
    where m.${mt} = tenant and lower(u.email) = lower(btrim(invitee_email))
  ) then
    ${fail("INVITATION_ALREADY_MEMBER", "% is already a member", "invitee_email")}
  end if;
  ${ctx.hook("before_invitation_create", [
    [id, "tenant"],
    ["text", "invitee_email"],
    ["text", "invitee_role"],
  ])}
  delete from ${t.table} i
  where i.${c("tenant")} = tenant
    and lower(i.${c("email")}) = lower(btrim(invitee_email))${open ? `\n    and ${open}` : ""};
  insert into ${t.table} (${present.map(([logical]) => c(logical)).join(", ")})
  values (${present.map(([, value]) => value).join(", ")})
  returning * into created;${
    t.extras.length === 0
      ? ""
      : `${writeExtraColumns(t.table, t.extras, "invite_member.fields", `x.${c("id")} = created.${c("id")}`)}
  select * into created from ${t.table} i where i.${c("id")} = created.${c("id")};`
  }${onAcceptInvite(ctx, t)}
  ${ctx.record({ type: "invitation.created", payload: `jsonb_build_object('invitationId', created.${c("id")}, 'organizationId', tenant::text, 'email', created.${c("email")}, 'role', created.${c("role")})`, subject: `'invitations/' || created.${c("id")}::text`, tenant: "tenant", audit: { category: "membership", targetType: "invitation", recordId: `created.${c("id")}::text` } })}
  return ${inviteJson(ctx, t, "created", "token", `created.${c("tenant")}`)};
end;
$$;

create or replace function ${ctx.fn("create_invitation")}(
  organization ${id},
  invitee_email text,
  invitee_role text default ${sqlString(defaultRole(ctx))},
  valid_for interval default ${validFor}
)
returns text
language sql
security invoker
set search_path = ''
as $$
  select ${ctx.fn("invite_member")}($1, $2, $3, $4) ->> 'token'
$$;

-- A new token and expiry for an open invitation; the old token stops working.
create or replace function ${ctx.fn("resend_invitation")}(invitation_id uuid, valid_for interval default ${validFor})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  token text := encode(extensions.gen_random_bytes(${String(bytes)}), 'hex');
  updated ${t.table};${p ? `\n  platform_updated ${p.table};` : ""}
begin${endedSessionCheck(ctx)}
  ${validity(ctx)}
  update ${t.table} i
  set ${c("tokenHash")} = ${tokenHash(ctx, "token")},
    ${c("expiresAt")} = now() + valid_for
  where i.${c("id")} = invitation_id${open ? ` and ${open}` : ""}${t.only("i")}
    and (${SERVICE_CALLER} or ${canManage(ctx, "i")})
  returning * into updated;
  if updated.${c("id")} is null then${platformResend}
    ${fail("INVITATION_INVALID", "No open invitation %", "invitation_id")}
  end if;
  ${ctx.record({ type: "invitation.resent", payload: `jsonb_build_object('invitationId', updated.${c("id")}, 'organizationId', updated.${c("tenant")}::text, 'email', updated.${c("email")})`, subject: `'invitations/' || updated.${c("id")}::text`, tenant: `updated.${c("tenant")}`, audit: { category: "membership", targetType: "invitation", recordId: `updated.${c("id")}::text` } })}
  return ${inviteJson(ctx, t, "updated", "token", `updated.${c("tenant")}`)};
end;
$$;
`;
}

/**
 * Whether the caller may manage tenant invitation row `alias` (revoke and
 * resend).
 */
function canManage(ctx: BlockSqlContext, alias: string): string {
  const tenant = `${alias}.${ctx.col("invitations", "tenant")}`;

  return `coalesce(better_supabase.member_can(auth.uid(), ${tenant}, ${modulePermission(ctx, "revoke", OPERATIONS["invitations.revoke"])}), false)`;
}

function close(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const p = platformTable(ctx);

  /**
   * Ends open invitations of `table` matching `where`: sets `logical`, or
   * deletes when the table lacks it.
   */
  const end = (table: InviteTable, logical: string, where: string) => {
    const open = openFilter(table, "i");
    const filter = `${where}${open ? ` and ${open}` : ""}${table.only("i")}`;

    return table.has(logical)
      ? `update ${table.table} i set ${table.col(logical)} = now() where ${filter}`
      : `delete from ${table.table} i where ${filter}`;
  };

  const hash = (table: InviteTable) =>
    `i.${table.col("tokenHash")} = ${tokenHash(ctx, "token")}`;

  const platformRevoke = p
    ? `
  ${end(p, "revokedAt", `i.${p.col("id")} = invitation_id and (${SERVICE_CALLER} or ${ctx.scope.platform(invitePlatform(ctx))})`)};
  if found then
    ${ctx.record({ type: "invitation.revoked", payload: "jsonb_build_object('invitationId', invitation_id, 'organizationId', null)", subject: "'invitations/' || invitation_id::text", audit: { category: "membership", targetType: "invitation", recordId: `invitation_id::text` } })}
    return true;
  end if;`
    : "";

  const platformDecline = (match: (table: InviteTable) => string) =>
    p
      ? `
  ${end(p, "declinedAt", `${match(p)} and i.${p.col("expiresAt")} >= now()`)}
  returning i.${p.col("id")} into declined_id;
  if declined_id is not null then
    ${ctx.record({ type: "invitation.declined", payload: "jsonb_build_object('invitationId', declined_id, 'organizationId', null)", subject: "'invitations/' || declined_id::text", audit: { category: "membership", targetType: "invitation", recordId: `declined_id::text` } })}
    return true;
  end if;`
      : "";

  const mine = (table: InviteTable) =>
    `i.${table.col("id")} = invitation_id and lower(i.${table.col("email")}) = invitee_email`;

  const confirmed = ctx.flag("requireConfirmedEmail", true)
    ? " and u.email_confirmed_at is not null"
    : "";

  return `
-- Revokes an open invitation (deletes it when revokedAt is mapped to null).
create or replace function ${ctx.fn("revoke_invitation")}(invitation_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  tenant text;
begin${endedSessionCheck(ctx)}
  ${end(t, "revokedAt", `i.${t.col("id")} = invitation_id and (${SERVICE_CALLER} or ${canManage(ctx, "i")})`)}
  returning i.${t.col("tenant")}::text into tenant;
  if found then
    ${ctx.record({ type: "invitation.revoked", payload: "jsonb_build_object('invitationId', invitation_id, 'organizationId', tenant)", subject: "'invitations/' || invitation_id::text", tenant: "tenant", audit: { category: "membership", targetType: "invitation", recordId: `invitation_id::text` } })}
    return true;
  end if;${platformRevoke}
  return false;
end;
$$;

-- The invitee declines with the token, signed in or not.
create or replace function ${ctx.fn("decline_invitation")}(token text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  declined_id uuid;
  tenant text;
begin${endedSessionCheck(ctx)}
  ${end(t, "declinedAt", `${hash(t)} and i.${t.col("expiresAt")} >= now()`)}
  returning i.${t.col("id")}, i.${t.col("tenant")}::text into declined_id, tenant;
  if declined_id is not null then
    ${ctx.record({ type: "invitation.declined", payload: "jsonb_build_object('invitationId', declined_id, 'organizationId', tenant)", subject: "'invitations/' || declined_id::text", tenant: "tenant", audit: { category: "membership", targetType: "invitation", recordId: `declined_id::text` } })}
    return true;
  end if;${platformDecline(hash)}
  return false;
end;
$$;

create or replace function ${ctx.fn("decline_invitation_by_id")}(invitation_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  declined_id uuid;
  tenant text;
  invitee_email text;
begin${endedSessionCheck(ctx)}
  select lower(u.email) into invitee_email
  from auth.users u
  where u.id = auth.uid()${confirmed};
  if invitee_email is null then
    return false;
  end if;
  ${end(t, "declinedAt", `${mine(t)} and i.${t.col("expiresAt")} >= now()`)}
  returning i.${t.col("id")}, i.${t.col("tenant")}::text into declined_id, tenant;
  if declined_id is not null then
    ${ctx.record({ type: "invitation.declined", payload: "jsonb_build_object('invitationId', declined_id, 'organizationId', tenant)", subject: "'invitations/' || declined_id::text", tenant: "tenant", audit: { category: "membership", targetType: "invitation", recordId: `declined_id::text` } })}
    return true;
  end if;${platformDecline(mine)}
  return false;
end;
$$;
`;
}

/** `invitation_preview(token)`: what the accept page shows before sign-in. */
function preview(ctx: BlockSqlContext): string {
  const t = tenantTable(ctx);
  const p = platformTable(ctx);
  const c = (logical: string) => `i.${t.col(logical)}`;
  const organization = organizationJson(ctx, c("tenant"));

  const json = (table: InviteTable, tenant: string, organization: string) =>
    `jsonb_build_object(
    'status', ${statusOf(table, "i")},
    'email', i.${table.col("email")},
    'role', i.${table.col("role")},
    'tenant', ${tenant},
    'expires_at', i.${table.col("expiresAt")},
    'organization', ${organization},
    'prefill', ${optionalCol(table, "i", "prefill", "'{}'::jsonb")}
  )`;

  const platform = p
    ? `
  if preview is null then
    select ${json(p, "null", "null")}, i.${p.col("id")}
    into preview, invitation
    from ${p.table} i
    where i.${p.col("tokenHash")} = ${tokenHash(ctx, "invitation_preview.token")}${p.only("i")};
  end if;`
    : "";

  return `
-- What an invitation link shows before sign-in: status (pending, accepted,
-- declined, revoked or expired), email, role, organization (id plus
-- blocks.invitations.options.previewColumns) and prefill. Null for an unknown token.
-- An invitation_preview_extra(invitation uuid) returns jsonb hook adds its
-- keys, such as a role's display name or branding from another table.
create or replace function ${ctx.fn("invitation_preview")}(token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  preview jsonb;
  invitation uuid;
begin
  select ${json(t, c("tenant"), organization)}, ${c("id")}
  into preview, invitation
  from ${t.table} i
  where ${c("tokenHash")} = ${tokenHash(ctx, "invitation_preview.token")}${t.only("i")};${platform}
  if preview is not null then
    preview := preview || ${ctx.fn("invitation_extra")}(invitation);
  end if;
  return preview;
end;
$$;
`;
}

function accept(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  by: "token" | "id" = "token",
): string {
  const t = tenantTable(ctx);

  const match = (table: InviteTable) =>
    by === "token"
      ? `i.${table.col("tokenHash")} = ${tokenHash(ctx, "token")}`
      : `i.${table.col("id")} = invitation_id`;

  const p = platformTable(ctx);
  const c = (logical: string) => t.col(logical);
  const id = ctx.idType;
  const fail = raise;
  const tenantCtx = ctx.of("memberships");
  const m = tenantCtx.table("memberships");
  const mt = tenantCtx.col("memberships", "tenant");
  const mu = tenantCtx.col("memberships", "user");
  const mr = tenantCtx.col("memberships", "role");
  const model = accessModel(ctx);

  const invitePermission = ctx.permission(
    "invite",
    OPERATIONS["invitations.invite"],
  );

  const storedRole = `invite.${t.col("role")}`;
  const role = roleValue(ctx, storedRole, `invite.${t.col("tenant")}`);

  const roleKnown = roleThrough(tenantCtx)
    ? `
  if ${role} is null then
    ${fail("INVITATION_ROLE_UNKNOWN", "Unknown role %", storedRole)}
  end if;`
    : "";

  /** Checks shared by both kinds of invitation in row `row`. */
  const invitee = (table: InviteTable, row: string) => {
    const col = (logical: string) => `${row}.${table.col(logical)}`;
    const open = openFilter(table, row);

    const confirmed = ctx.flag("requireConfirmedEmail", true)
      ? `
  -- The email claim alone does not prove the address: an unconfirmed sign-up carries it too.
  if not exists (
    select 1 from auth.users u
    where u.id = me and u.email_confirmed_at is not null and lower(u.email) = lower(${col("email")})
  ) then
    ${fail("INVITATION_EMAIL_UNCONFIRMED", "Confirm your email address before accepting the invitation")}
  end if;`
      : "";

    const self = table.has("invitedBy")
      ? `
  if ${col("invitedBy")} = me then
    ${fail("INVITATION_SELF", "You cannot accept your own invitation")}
  end if;`
      : "";

    return `if not (${open || "true"}) then
    ${fail("INVITATION_INVALID", "The invitation is invalid or has expired")}
  end if;
  if ${col("expiresAt")} < now() then
    ${fail("INVITATION_EXPIRED", "The invitation has expired; ask for a new one")}
  end if;
  if lower(${col("email")}) <> lower(coalesce(auth.jwt() ->> 'email', '')) then
    ${fail("INVITATION_EMAIL_MISMATCH", "The invitation is for another email address")}
  end if;${confirmed}${self}`;
  };

  // The inviter's authority is checked again: a role or permission they
  // lost after inviting must not reach the invitee.
  const inviter = t.has("invitedBy") ? `invite.${c("invitedBy")}` : undefined;
  const forUser = model === "provider" ? providerForUser(layout) : undefined;

  const assignAs = hasCanAssignAs(ctx, layout)
    ? `
    if ${inviter} is not null
      and not better_supabase.can_assign_as(${inviter}, invite.${c("tenant")}, ${assignableRole(ctx, `invite.${c("role")}`)}) then
      ${fail("INVITATION_INVITER_REVOKED", "The person who invited you can no longer assign that role")}
    end if;`
    : "";

  const recheck =
    inviter && model === "provider" && !(forUser?.permitted && forUser.has)
      ? `
    -- The provider model answers for the caller only, so the inviter's
    -- invite permission was checked when they invited, not here.${assignAs}`
      : inviter
        ? `
    if ${inviter} is not null
      and better_supabase.can_user(${inviter}, ${sqlString(tenantScope(ctx))}, invite.${c("tenant")}, ${invitePermission}) is false then
      ${fail("INVITATION_INVITER_REVOKED", "The person who invited you can no longer invite members")}
    end if;${assignAs}`
        : "";

  let platformAccept = "";

  if (p) {
    const pc = (logical: string) => p.col(logical);
    const assignment = platformAssignment(ctx);

    const inviterCeiling = assignment.inviterCanAssign(
      `pinvite.${pc("invitedBy")}`,
      `pinvite.${pc("role")}`,
    );

    const platformInviter =
      p.has("invitedBy") && (assignment.recheck || forUser?.has)
        ? `
  if pinvite.${pc("invitedBy")} is not null and not (
    coalesce(better_supabase.platform_can(pinvite.${pc("invitedBy")}, ${invitePlatform(ctx)}), false)${inviterCeiling ? `\n    and ${inviterCeiling}` : ""}
  ) then
    ${fail("INVITATION_INVITER_REVOKED", "The person who invited you can no longer assign that role")}
  end if;`
        : "";

    platformAccept = `
  select * into pinvite
  from ${p.table} i
  where ${match(p)}${p.only("i")}
  for update;
  if pinvite.${pc("id")} is not null then
  ${invitee(p, "pinvite")}${platformInviter}
  if ${assignment.assign(`pinvite.${pc("role")}`)} is null then
    ${fail("INVITATION_ROLE_UNKNOWN", "Unknown platform role %", `pinvite.${pc("role")}`)}
  end if;
  perform set_config('${ACCEPTING_SETTING}', pinvite.${pc("id")}::text, true);
  insert into ${assignment.table} (${assignment.user}, ${assignment.role})
  values (me, ${assignment.assign(`pinvite.${pc("role")}`)})
  on conflict do nothing;
  perform set_config('${ACCEPTING_SETTING}', '', true);
  update ${p.table}
  set ${pc("acceptedAt")} = now()${p.has("acceptedBy") ? `, ${pc("acceptedBy")} = me` : ""}
  where ${pc("id")} = pinvite.${pc("id")};
  ${ctx.hook("after_invitation_accept", [
    ["uuid", `pinvite.${pc("id")}`],
    ["uuid", "me"],
  ])}
  ${ctx.record({ type: "invitation.accepted", payload: `jsonb_build_object('invitationId', pinvite.${pc("id")}, 'organizationId', null, 'email', pinvite.${pc("email")}, 'role', pinvite.${pc("role")})`, subject: `'invitations/' || pinvite.${pc("id")}::text`, audit: { category: "membership", targetType: "invitation", recordId: `pinvite.${pc("id")}::text` } })}
  return null;
  end if;`;
  }

  return `${
    by === "token"
      ? `
-- Accepts with the token for the signed-in user, whose confirmed email must
-- match, and returns the tenant (null for a platform invitation).
create or replace function ${ctx.fn("accept_invitation")}(token text)`
      : `
create or replace function ${ctx.fn("accept_invitation_by_id")}(invitation_id uuid)`
  }
returns ${id}
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  me uuid := auth.uid();
  invite ${t.table};${p ? `\n  pinvite ${p.table};` : ""}
begin${endedSessionCheck(ctx)}
  if me is null then
    ${fail("INVITATION_SIGN_IN", "Sign in to accept an invitation")}
  end if;
  select * into invite
  from ${t.table} i
  where ${match(t)}${t.only("i")}
  for update;
  if invite.${c("id")} is null then${platformAccept}
    ${fail("INVITATION_INVALID", "The invitation is invalid or has expired")}
  end if;
  ${invitee(t, "invite")}
  if better_supabase.tenant_disabled(invite.${c("tenant")}) or ${organizationMissing(ctx, `invite.${c("tenant")}`)} then
    ${fail("INVITATION_INVALID", "The invitation is invalid or has expired")}
  end if;
  if exists (select 1 from ${m} m where m.${mt} = invite.${c("tenant")} and m.${mu} = me) then
    ${fail("INVITATION_ALREADY_MEMBER", "You are already a member")}
  end if;${recheck}${roleKnown}
  perform set_config('${ACCEPTING_SETTING}', invite.${c("id")}::text, true);
  insert into ${m} (${mt}, ${mu}, ${mr})
  values (invite.${c("tenant")}, me, ${role});${onAcceptGrant(ctx, t)}
  perform set_config('${ACCEPTING_SETTING}', '', true);
  update ${t.table}
  set ${c("acceptedAt")} = now()${t.has("acceptedBy") ? `, ${c("acceptedBy")} = me` : ""}
  where ${c("id")} = invite.${c("id")};
  ${ctx.hook("after_invitation_accept", [
    ["uuid", `invite.${c("id")}`],
    ["uuid", "me"],
  ])}
  ${ctx.record({ type: "invitation.accepted", payload: `jsonb_build_object('invitationId', invite.${c("id")}, 'organizationId', invite.${c("tenant")}::text, 'email', invite.${c("email")}, 'role', invite.${c("role")})`, subject: `'invitations/' || invite.${c("id")}::text`, tenant: `invite.${c("tenant")}`, audit: { category: "membership", targetType: "invitation", recordId: `invite.${c("id")}::text` } })}
  ${memberAddedRecord(ctx, { tenant: `invite.${c("tenant")}`, user: "me", role: `invite.${c("role")}` })}
  return invite.${c("tenant")};
end;
$$;
`;
}

const ACCEPTING_SETTING = "better_supabase.accepting_invitation";

function acceptingInvitation(ctx: BlockSqlContext): string {
  return `
create or replace function ${ctx.fn("accepting_invitation")}()
returns uuid
language sql
stable
set search_path = ''
as $$
  select nullif(current_setting('${ACCEPTING_SETTING}', true), '')::uuid
$$;
`;
}

function invitationsSql(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const id = ctx.idType;

  const grant = (
    fn: string,
    args: string,
    roles: string,
    revokeFrom = "public, anon",
  ) =>
    `revoke execute on function ${ctx.fn(fn)}(${args}) from ${revokeFrom};
grant execute on function ${ctx.fn(fn)}(${args}) to ${roles};`;

  return `${schemaPreamble(ctx)}
${tenantTableSql(ctx)}${platformTableSql(ctx)}${platformRoleScope(ctx)}${invitationExtra(ctx)}${invite(ctx)}${inviteWithinSeats(ctx)}${resendInvitations(ctx, sqlString(ctx.text("validFor", "7 days")))}${updateInvitation(ctx)}${close(ctx)}${preview(ctx)}${acceptingInvitation(ctx)}${accept(ctx, layout)}${accept(ctx, layout, "id")}${myInvitations(ctx)}
${grant("invite_member", `${id}, text, text, interval, jsonb${extraFieldsArg(tenantTable(ctx).extras).type}${onAcceptParam(ctx).type}`, "authenticated, service_role")}
${grant("invite_within_seats", `${id}, text, text, interval`, "authenticated, service_role")}
${grant("create_invitation", `${id}, text, text, interval`, "authenticated, service_role")}
${grant("resend_invitation", "uuid, interval", "authenticated, service_role")}
${grant("resend_invitations", "uuid[], interval", "authenticated, service_role")}
${grant("update_invitation", `uuid, text, text, jsonb${onAcceptParam(ctx).type}`, "authenticated, service_role")}
${grant("revoke_invitation", "uuid", "authenticated, service_role")}
${grant("decline_invitation", "text", "anon, authenticated, service_role", "public")}
${grant("invitation_preview", "text", "anon, authenticated, service_role", "public")}
${grant("accept_invitation", "text", "authenticated")}
${grant("accept_invitation_by_id", "uuid", "authenticated")}
${grant("decline_invitation_by_id", "uuid", "authenticated")}
${grant("my_invitations", "", "authenticated")}
${grant("accepting_invitation", "", "authenticated, service_role")}`;
}

export const INVITATIONS: BlockSqlDefinition = {
  internal: ["invitation_tenant_ids", "platform_invitations_readable"],
  name: "invitations",
  scopes: ["tenant"],
  title: "Invitations",
  description:
    "invite_member(tenant, email, role) returns a single-use token whose hash is stored; accept_invitation(token) checks the signed-in user's confirmed email and, again, the inviter's authority. Roles follow the access model; a null tenant invites to a platform role, stored in platform_invitations.",
  requires: ["memberships", "permissions", "updated-at"],
  integrates: ["entitlements", "organizations", "profiles", "teams"],
  providerFunctions: ["idsWithFor", "isPlatformFor", "canAssignFor"],
  target: "schema",
  version: 2,
  modes: ["managed", "custom"],
  names: NAMES,
  contract: (ctx) => [
    {
      name: "invite_member",
      args: [
        "{id}",
        "text",
        "text",
        "interval",
        "jsonb",
        ...extraFieldsArg(tenantTable(ctx).extras).contract,
        ...(onAcceptParam(ctx).type === "" ? [] : ["jsonb"]),
      ],
      returns: "jsonb",
    },
    {
      name: "invite_within_seats",
      args: ["{id}", "text", "text", "interval"],
      returns: "jsonb",
    },
    { name: "accept_invitation", args: ["text"], returns: "{id}" },
    { name: "invitation_preview", args: ["text"], returns: "jsonb" },
    { name: "decline_invitation", args: ["text"], returns: "boolean" },
    { name: "accept_invitation_by_id", args: ["uuid"], returns: "{id}" },
    { name: "decline_invitation_by_id", args: ["uuid"], returns: "boolean" },
    { name: "my_invitations", args: [], returns: "jsonb" },
    { name: "accepting_invitation", args: [], returns: "uuid" },
    { name: "revoke_invitation", args: ["uuid"], returns: "boolean" },
    { name: "resend_invitation", args: ["uuid", "interval"], returns: "jsonb" },
    {
      name: "resend_invitations",
      args: ["uuid[]", "interval"],
      returns: "jsonb",
    },
    {
      name: "update_invitation",
      args: [
        "uuid",
        "text",
        "text",
        "jsonb",
        ...(onAcceptParam(ctx).type === "" ? [] : ["jsonb"]),
      ],
      returns: "jsonb",
    },
  ],
  deprecated: [
    {
      kind: "column",
      symbol: "invitations.org_id",
      use: "invitations.organization_id",
      since: "0.5.0",
      removed: "0.5.0",
    },
  ],
  build: invitationsSql,
};
