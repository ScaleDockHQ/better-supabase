import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";
import { fail } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

/** `schema.function`, the same shape as `claimsHook`. */
const QUALIFIED = /^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$/;

/** A session kind name: letters, digits and underscores. */
const KIND_NAME = /^[a-z][a-z0-9_]*$/;

/** An interval literal such as `1 hour` or `30 minutes`. */
const INTERVAL = /^[0-9][0-9a-z ]*$/;

export interface SupportKindDeny {
  readonly blocks: readonly string[];
  readonly functions: readonly string[];
  readonly tables: readonly string[];
  /** Permission keys this kind cannot use, including reads. */
  readonly permissions: readonly string[];
}

export interface SupportKindSpec {
  readonly name: string;
  readonly scoped: boolean;
  readonly maxTtl: string | undefined;
  /**
   * The permission the partner authorizer requires. Only `reseller_support`
   * reads it. The default is `partner.user.impersonate`.
   */
  readonly permission: string | undefined;
  readonly deny: SupportKindDeny;
}

export interface SupportKinds {
  /** Tried in order. The platform authorizer is always first. */
  readonly authorizers: readonly string[];
  readonly kinds: readonly SupportKindSpec[];
  readonly excludeTargets: readonly string[];
  /** The platform authorizer's `schema.function` name, unquoted. */
  readonly platformAuthorizer: string;
}

const EMPTY_DENY: SupportKindDeny = {
  blocks: [],
  functions: [],
  tables: [],
  permissions: [],
};

const PERMISSION_KEY = /^[a-z][a-zA-Z0-9_.]*$/;

function qualifiedList(value: unknown, where: string): readonly string[] {
  if (value === undefined) {
    return [];
  }

  if (
    !Array.isArray(value) ||
    !value.every((item) => typeof item === "string")
  ) {
    throw new TypeError(`${where} must be a list of schema.function names`);
  }

  for (const name of value) {
    if (!QUALIFIED.test(name)) {
      throw new TypeError(
        `${where} entries must be schema.function, not "${name}"`,
      );
    }
  }

  return value;
}

function stringList(value: unknown, where: string): readonly string[] {
  if (value === undefined) {
    return [];
  }

  if (
    !Array.isArray(value) ||
    !value.every((item) => typeof item === "string")
  ) {
    throw new TypeError(`${where} must be a list of strings`);
  }

  return value;
}

function denyOf(value: unknown, where: string): SupportKindDeny {
  if (value === undefined) {
    return EMPTY_DENY;
  }

  if (!isRecord(value)) {
    throw new TypeError(`${where} must be an object`);
  }

  const permissions = stringList(value["permissions"], `${where}.permissions`);

  for (const key of permissions) {
    if (!PERMISSION_KEY.test(key)) {
      throw new TypeError(
        `${where}.permissions keys must match ${PERMISSION_KEY.source}, not "${key}"`,
      );
    }
  }

  return {
    blocks: stringList(value["blocks"], `${where}.blocks`),
    functions: stringList(value["functions"], `${where}.functions`),
    tables: stringList(value["tables"], `${where}.tables`),
    permissions,
  };
}

function kindOf(name: string, value: unknown): SupportKindSpec {
  if (!KIND_NAME.test(name)) {
    throw new TypeError(
      `blocks.impersonation.options.kinds keys must match ${KIND_NAME.source}, not "${name}"`,
    );
  }

  if (!isRecord(value)) {
    throw new TypeError(
      `blocks.impersonation.options.kinds.${name} must be an object`,
    );
  }

  const maxTtl = value["maxTtl"];

  if (
    maxTtl !== undefined &&
    (typeof maxTtl !== "string" || !INTERVAL.test(maxTtl))
  ) {
    throw new TypeError(
      `blocks.impersonation.options.kinds.${name}.maxTtl must be an interval such as "1 hour"`,
    );
  }

  const scoped = value["scoped"];

  if (scoped !== undefined && typeof scoped !== "boolean") {
    throw new TypeError(
      `blocks.impersonation.options.kinds.${name}.scoped must be a boolean`,
    );
  }

  const permission = value["permission"];

  if (
    permission !== undefined &&
    (typeof permission !== "string" || !PERMISSION_KEY.test(permission))
  ) {
    throw new TypeError(
      `blocks.impersonation.options.kinds.${name}.permission must be a permission key`,
    );
  }

  return {
    name,
    scoped: scoped === true,
    maxTtl: typeof maxTtl === "string" ? maxTtl : undefined,
    permission: typeof permission === "string" ? permission : undefined,
    deny: denyOf(
      value["deny"],
      `blocks.impersonation.options.kinds.${name}.deny`,
    ),
  };
}

/**
 * Parsed `authorize`, `kinds` and `excludeTargets`. Absent options keep today's
 * platform gate.
 */
export function supportKinds(ctx: BlockSqlContext): SupportKinds {
  const platformAuthorizer = `${ctx.schemaName}.${ctx.fnName("platform_support_authorizer")}`;

  const configured = qualifiedList(
    ctx.option("authorize"),
    "blocks.impersonation.options.authorize",
  );

  const authorizers = [
    platformAuthorizer,
    ...configured.filter((name) => name !== platformAuthorizer),
  ];

  const raw = ctx.option("kinds");
  const kinds: SupportKindSpec[] = [];

  if (raw !== undefined) {
    if (!isRecord(raw)) {
      throw new TypeError(
        "blocks.impersonation.options.kinds must be an object of kind names",
      );
    }

    for (const [name, value] of Object.entries(raw)) {
      kinds.push(kindOf(name, value));
    }
  }

  const extra = kinds.filter((kind) => kind.name !== "support");
  const custom = authorizers.filter((name) => name !== platformAuthorizer);

  if (extra.length > 0 && custom.length === 0) {
    throw new TypeError(
      `blocks.impersonation.options.kinds names ${extra.map((kind) => kind.name).join(", ")}, which the platform authorizer cannot return. Add an authorize function that returns them.`,
    );
  }

  return {
    authorizers,
    kinds,
    excludeTargets: excludeTargetsOf(ctx, kinds),
    platformAuthorizer,
  };
}

/**
 * `excludeTargets` when set, including an empty list. A configured
 * `reseller_support` kind otherwise refuses partner staff, so one partner
 * cannot open a session as another partner's member.
 */
function excludeTargetsOf(
  ctx: BlockSqlContext,
  kinds: readonly SupportKindSpec[],
): readonly string[] {
  const configured = ctx.option("excludeTargets");

  if (configured !== undefined) {
    return qualifiedList(
      configured,
      "blocks.impersonation.options.excludeTargets",
    );
  }

  const reseller = kinds.some((kind) => kind.name === "reseller_support");

  if (!reseller || !ctx.installed("partners")) {
    return [];
  }

  const partners = ctx.of("partners");

  return [`${partners.schemaName}.${partners.fnName("is_partner_member")}`];
}

/** Whether any kind denies functions, tables or whole blocks. */
export function supportDenyActive(kinds: SupportKinds): boolean {
  return kinds.kinds.some(
    (kind) =>
      kind.deny.blocks.length > 0 ||
      kind.deny.functions.length > 0 ||
      kind.deny.tables.length > 0 ||
      kind.deny.permissions.length > 0,
  );
}

function authorizerType(ctx: BlockSqlContext): string {
  return `uuid, uuid, ${ctx.idType}, jsonb`;
}

/**
 * The default authorizer: today's `is_platform(start)` check, as a session of
 * kind `support`.
 */
export function platformAuthorizerSql(ctx: BlockSqlContext): string {
  const isPlatform = ctx.of("permissions").fn("is_platform");

  return `-- The default support authorizer. A configured authorize list is tried after it.
-- It returns one row when the caller may start a platform support session.
create or replace function ${ctx.fn("platform_support_authorizer")}(
  admin uuid,
  target uuid,
  organization_id ${ctx.idType},
  metadata jsonb
)
returns table (kind text, read_only_forced boolean, max_ttl interval, grant_ref text)
language sql
stable
security definer
set search_path = ''
as $$
  select 'support'::text, false, null::interval, null::text
  where ${isPlatform}(${ctx.permission("start", OPERATIONS["impersonation.start"])})
$$;
revoke execute on function ${ctx.fn("platform_support_authorizer")}(${authorizerType(ctx)}) from public, anon, authenticated;
grant execute on function ${ctx.fn("platform_support_authorizer")}(${authorizerType(ctx)}) to service_role;`;
}

/** Allowed kind names, always including `support`. */
function allowedKinds(kinds: SupportKinds): readonly string[] {
  return [
    "support",
    ...kinds.kinds
      .map((kind) => kind.name)
      .filter((name) => name !== "support"),
  ];
}

/**
 * PL/pgSQL that fills `session_kind`, `read_only_forced`, `auth_max_ttl` and
 * `session_grant`. The service role skips authorizers and keeps today's gate.
 */
export function resolveKindSql(
  ctx: BlockSqlContext,
  kinds: SupportKinds,
): string {
  const calls = kinds.authorizers
    .map((name) => {
      const signature = `${name}(${authorizerType(ctx)})`;

      return `  if session_kind is null then
    if to_regprocedure(${sqlString(signature)}) is null then
      ${fail("IMPERSONATION_AUTHORIZER_MISSING", `Support authorizer ${name} is not installed`)}
    end if;
    select a.kind, a.read_only_forced, a.max_ttl, a.grant_ref
      into session_kind, read_only_forced, auth_max_ttl, session_grant
    from ${name}(admin, target, tenant, coalesce(metadata, '{}'::jsonb) || case when kind is null then '{}'::jsonb else jsonb_build_object('kind', kind) end) a;
    if session_kind is null then
      read_only_forced := false;
      auth_max_ttl := null;
      session_grant := null;
    end if;
  end if;`;
    })
    .join("\n");

  const allowed = sqlString(`{${allowedKinds(kinds).join(",")}}`);

  const scoped = kinds.kinds
    .filter((kind) => kind.scoped)
    .map((kind) => kind.name);

  const scopedList =
    scoped.length === 0
      ? "false"
      : `session_kind = any (${sqlString(`{${scoped.join(",")}}`)}::text[])`;

  const kindTtl = kinds.kinds.filter((kind) => kind.maxTtl !== undefined);

  const kindTtlCase =
    kindTtl.length === 0
      ? "null::interval"
      : `case session_kind ${kindTtl.map((kind) => `when ${sqlString(kind.name)} then ${sqlString(kind.maxTtl!)}::interval`).join(" ")} else null::interval end`;

  return `  session_kind := null;
  read_only_forced := false;
  auth_max_ttl := null;
  session_grant := null;
  if service then
    session_kind := coalesce(nullif(kind, ''), 'support');
  else
${calls}
    if session_kind is null then
      ${fail("IMPERSONATION_FORBIDDEN", "Not allowed to start a support session")}
    end if;
  end if;
  if session_kind <> all (${allowed}::text[]) then
    ${fail("IMPERSONATION_KIND", "This support session kind is not configured", "22023")}
  end if;
  if kind is not null and kind <> session_kind then
    ${fail("IMPERSONATION_KIND", "The authorizer returned a different session kind", "22023")}
  end if;
  kind_scoped := ${scopedList};
  if kind_scoped and tenant is null then
    ${fail("IMPERSONATION_TENANT_REQUIRED", "This support session kind requires organization_id", "22023")}
  end if;${membershipCheck(ctx, kinds)}
  ttl_limit := ${sqlString(ctx.text("maxTtl", "4 hours"))}::interval;
  if auth_max_ttl is not null and auth_max_ttl < ttl_limit then
    ttl_limit := auth_max_ttl;
  end if;
  if ${kindTtlCase} is not null and (${kindTtlCase}) < ttl_limit then
    ttl_limit := ${kindTtlCase};
  end if;
  if read_only_forced then
    read_only := true;
  end if;`;
}

function membershipCheck(ctx: BlockSqlContext, kinds: SupportKinds): string {
  if (
    !kinds.kinds.some((kind) => kind.scoped) ||
    !ctx.installed("memberships")
  ) {
    return "";
  }

  const members = ctx.of("memberships");
  const table = members.table("memberships");
  const tenant = members.col("memberships", "tenant");
  const user = members.col("memberships", "user");

  const disabled = members.has("memberships", "disabledAt")
    ? ` and m.${members.col("memberships", "disabledAt")} is null`
    : "";

  return `
  if kind_scoped and not exists (
    select 1 from ${table} m
    where m.${tenant} = tenant and m.${user} = target${disabled}
      and not better_supabase.user_disabled(target)
      and not better_supabase.tenant_disabled(m.${tenant})
  ) then
    ${fail("IMPERSONATION_TARGET_NOT_MEMBER", "The target is not an active member of that organization")}
  end if;`;
}

/**
 * Predicates that refuse a target for every kind, after the platform-staff
 * check.
 */
export function excludeTargetsSql(kinds: SupportKinds): string {
  return kinds.excludeTargets
    .map((name) => {
      const signature = `${name}(uuid)`;

      return `
  if to_regprocedure(${sqlString(signature)}) is null then
    ${fail("IMPERSONATION_PREDICATE_MISSING", `Support excludeTargets function ${name} is not installed`)}
  end if;
  if ${name}(target) then
    ${fail("IMPERSONATION_TARGET_EXCLUDED", "This user cannot be the target of a support session")}
  end if;`;
    })
    .join("");
}

/**
 * Calls the 6-argument `before_support_start` when it exists, and the original
 * 4-argument hook otherwise.
 */
export function beforeStartHookSql(ctx: BlockSqlContext): string {
  const target = ctx.hookTarget("before_support_start");
  const six = `${target}(uuid, uuid, text, jsonb, ${ctx.idType}, text)`;
  const four = `${target}(uuid, uuid, text, jsonb)`;

  return `declare
    v_hook regprocedure := to_regprocedure(${sqlString(six)});
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text, $4::jsonb, $5::${ctx.idType}, $6::text)', v_hook::oid::regproc)
        using admin, target, reason, metadata, tenant, session_kind;
    else
      v_hook := to_regprocedure(${sqlString(four)});
      if v_hook is not null then
        execute format('select %s($1::uuid, $2::uuid, $3::text, $4::jsonb)', v_hook::oid::regproc)
          using admin, target, reason, metadata;
      end if;
    end if;
  end;`;
}

/** Kind names a scoped session uses. Empty when no kind is scoped. */
export function scopedKindNames(kinds: SupportKinds): readonly string[] {
  return kinds.kinds.filter((kind) => kind.scoped).map((kind) => kind.name);
}

/** The deny document for a `kinds` option, or `{}` when it denies nothing. */
export function supportDenyDocument(kindsOption: unknown): string {
  if (kindsOption === undefined) {
    return "{}";
  }

  if (!isRecord(kindsOption)) {
    throw new TypeError(
      "blocks.impersonation.options.kinds must be an object of kind names",
    );
  }

  return supportDenyJson({
    authorizers: [],
    kinds: Object.entries(kindsOption).map(([name, value]) =>
      kindOf(name, value),
    ),
    excludeTargets: [],
    platformAuthorizer: "",
  });
}

/** Tables a configured kind denies, lowercased. Empty when nothing is denied. */
export function supportDenyTables(kindsOption: unknown): ReadonlySet<string> {
  if (kindsOption === undefined || !isRecord(kindsOption)) {
    return new Set();
  }

  const tables = new Set<string>();

  for (const [name, value] of Object.entries(kindsOption)) {
    for (const table of kindOf(name, value).deny.tables) {
      tables.add(table.toLowerCase());
    }
  }

  return tables;
}

/**
 * Jsonb constant the prelude's `support_kind_allows` reads. Empty when no kind
 * denies anything.
 */
export function supportDenyJson(kinds: SupportKinds): string {
  const body: Record<string, SupportKindDeny> = {};

  for (const kind of kinds.kinds) {
    if (
      kind.deny.blocks.length > 0 ||
      kind.deny.functions.length > 0 ||
      kind.deny.tables.length > 0 ||
      kind.deny.permissions.length > 0
    ) {
      body[kind.name] = kind.deny;
    }
  }

  return JSON.stringify(body);
}

/** Columns an installed database gains when impersonation moves from 3 to 4. */
export function impersonationUpgradeSql(ctx: BlockSqlContext): string {
  const sessions = ctx.table("sessions");
  const c = (logical: string) => ctx.col("sessions", logical);
  const id = ctx.idType;

  return `alter table ${sessions} add column if not exists ${c("kind")} text not null default 'support';
alter table ${sessions} add column if not exists ${c("tenantScoped")} boolean not null default false;
alter table ${sessions} add column if not exists ${c("grantRef")} text;
create index if not exists support_sessions_grant_idx on ${sessions} (${c("grantRef")}) where ${c("endedAt")} is null;
alter table ${sessions} drop constraint if exists support_sessions_ended_by_check;
alter table ${sessions} add constraint support_sessions_ended_by_check check (${c("endedBy")} in ('admin', 'expired', 'revoked', 'grant_revoked'));
drop function if exists ${ctx.fn("start_support_session")}(uuid, text, interval, boolean, jsonb, ${id}, uuid);
drop function if exists ${ctx.fn("support_target_claims")}(uuid);
drop function if exists ${ctx.fn("apply_support_grant_end")}(text);`;
}
