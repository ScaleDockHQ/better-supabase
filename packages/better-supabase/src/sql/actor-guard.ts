import type { BlockSqlLayout } from "./module-types.ts";

import { fillTemplate, templatePlaceholders } from "../core/access-sql.ts";
import { sqlString } from "../core/template.ts";
import { moduleContext } from "./module-context.ts";
import {
  supportDenyDocument,
  supportDenyTables,
} from "./modules/support-kinds.ts";
import { closingParen, getPolicies } from "./policy.ts";
import {
  ACTOR_APPROVAL_FORBIDDEN,
  CALLER_IS_PRINCIPAL,
  CALLER_IS_PRINCIPAL_FUNCTION,
  SERVICE_CALLER,
} from "./shared.ts";

/**
 * Functions granted to `authenticated` that write, but a read-only support or
 * impersonation session may still call. Ending or starting the session is how
 * that session is left.
 */
export const WRITE_GUARD_ALLOWLIST: ReadonlySet<string> = new Set([
  "end_support_session",
  "start_support_session",
  "expire_support_sessions",
  // Runs for every request, including reads. It only counts the request.
  "check_request",
]);

function denyDocument(layout: BlockSqlLayout): string {
  return supportDenyDocument(
    layout.modules?.["impersonation"]?.options?.["kinds"],
  );
}

const TENANT_MODULES: ReadonlySet<string> = new Set([
  "impersonation",
  "organizations",
  "memberships",
  "permissions",
  "partners",
]);

/**
 * Whether the app has tenants a support session could be scoped to. An app with
 * none gets no tenant claim reader.
 */
function hasTenants(
  layout: BlockSqlLayout,
  installed: readonly string[],
): boolean {
  return (
    installed.some((name) => TENANT_MODULES.has(name)) ||
    layout.accessProvider !== undefined ||
    layout.entitlementsProvider !== undefined
  );
}

const SUPPORT_TENANT_ID = `
create or replace function better_supabase.support_tenant_id()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      and (select better_supabase.support_session_live())
    then nullif(auth.jwt() -> 'act' ->> 'tenant_id', '')
    else null
  end
$$;
revoke execute on function better_supabase.support_tenant_id() from public;
grant execute on function better_supabase.support_tenant_id() to anon, authenticated, service_role;
`;

const SCOPED_SUPPRESSED = `-- True when a support token must not use platform roles: the session has
-- ended, or it is scoped to one tenant.
create or replace function better_supabase.support_platform_suppressed()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select auth.jwt() -> 'act' ->> 'kind' = 'support'
    and (
      not (select better_supabase.support_session_live())
      or nullif(auth.jwt() -> 'act' ->> 'tenant_id', '') is not null
    )
$$;`;

const UNSCOPED_SUPPRESSED = `-- True when a support token must not use platform roles: the session has ended.
create or replace function better_supabase.support_platform_suppressed()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select auth.jwt() -> 'act' ->> 'kind' = 'support'
    and not (select better_supabase.support_session_live())
$$;`;

/**
 * Session liveness and the claim readers an authorization provider calls.
 * `support_session_live` looks up the sessions table only when impersonation is
 * installed. Otherwise it is true, so a layout without that module keeps
 * today's write check. A token with no `act`, and an `act` that is not
 * `support`, are live: this helper only ends a support session.
 *
 * The lookup is plpgsql. The sessions table is created by a later file, and a
 * SQL function would refuse to be created until that table exists.
 */
export function supportSessionSql(
  layout: BlockSqlLayout,
  installed: readonly string[],
): string {
  const lookup = installed.includes("impersonation");

  const live = lookup
    ? supportSessionLiveBody(layout, installed)
    : "select true";

  const permission = supportKindAllowsPermissionBody(layout);
  const tenants = hasTenants(layout, installed);

  return `
create or replace function better_supabase.support_session_live()
returns boolean
language ${lookup ? "plpgsql" : "sql"}
stable
security definer
set search_path = ''
as $$
  ${live}
$$;
revoke execute on function better_supabase.support_session_live() from public;
grant execute on function better_supabase.support_session_live() to anon, authenticated, service_role;
${tenants ? SUPPORT_TENANT_ID : ""}
create or replace function better_supabase.support_session_kind()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      and (select better_supabase.support_session_live())
    then nullif(auth.jwt() -> 'act' ->> 'session_kind', '')
    else null
  end
$$;
revoke execute on function better_supabase.support_session_kind() from public;
grant execute on function better_supabase.support_session_kind() to anon, authenticated, service_role;

${tenants ? SCOPED_SUPPRESSED : UNSCOPED_SUPPRESSED}
revoke execute on function better_supabase.support_platform_suppressed() from public;
grant execute on function better_supabase.support_platform_suppressed() to anon, authenticated, service_role;

create or replace function better_supabase.support_kind_allows_permission(permission text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  ${permission}
$$;
revoke execute on function better_supabase.support_kind_allows_permission(text) from public;
grant execute on function better_supabase.support_kind_allows_permission(text) to anon, authenticated, service_role;`;
}

function supportSessionLiveBody(
  layout: BlockSqlLayout,
  installed: readonly string[],
): string {
  const ctx = moduleContext("impersonation", layout, installed);
  const sessions = ctx.table("sessions");
  const id = ctx.col("sessions", "id");
  const ended = ctx.col("sessions", "endedAt");
  const expires = ctx.col("sessions", "expiresAt");

  return `declare
  claimed text := auth.jwt() -> 'act' ->> 'session_id';
begin
  if auth.jwt() -> 'act' is null then
    return true;
  end if;
  if coalesce(auth.jwt() -> 'act' ->> 'kind', '') <> 'support' then
    return true;
  end if;
  if claimed is null or not pg_input_is_valid(claimed, 'uuid') then
    return false;
  end if;
  return coalesce((
    select s.${ended} is null and s.${expires} > now()
    from ${sessions} s
    where s.${id} = claimed::uuid
  ), false);
end`;
}

function supportKindAllowsPermissionBody(layout: BlockSqlLayout): string {
  const document = denyDocument(layout);

  if (!document.includes('"permissions"')) {
    return "select true";
  }

  return `select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      and not (select better_supabase.support_session_live()) then false
    else not coalesce(
      (${sqlString(document)}::jsonb -> coalesce(auth.jwt() -> 'act' ->> 'session_kind', ''))
        -> 'permissions' ? permission,
      false)
  end`;
}

/** True unless a scoped or ended support session is using platform roles. */
export function supportPlatformOpen(): string {
  return "not (select better_supabase.support_platform_suppressed())";
}

/** True unless the current support kind denies this permission key. */
export function supportPermissionOpen(permissionSql: string): string {
  return `(select better_supabase.support_kind_allows_permission(${permissionSql}))`;
}

/**
 * True unless `act.session_kind` denies this function, block or table. Created
 * only when a kind configures `deny`, so a default install never calls it.
 */
export function supportKindAllowsFunction(layout: BlockSqlLayout): string {
  const document = denyDocument(layout);

  if (document === "{}") {
    return "";
  }

  return `
create or replace function better_supabase.support_kind_allows(subject text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      then (select better_supabase.support_session_live())
    else true
  end
  and not coalesce(
    (${sqlString(document)}::jsonb -> coalesce(auth.jwt() -> 'act' ->> 'session_kind', ''))
      -> 'functions' ? subject
    or (${sqlString(document)}::jsonb -> coalesce(auth.jwt() -> 'act' ->> 'session_kind', ''))
      -> 'blocks' ? subject
    or (${sqlString(document)}::jsonb -> coalesce(auth.jwt() -> 'act' ->> 'session_kind', ''))
      -> 'tables' ? subject,
    false)
$$;
revoke execute on function better_supabase.support_kind_allows(text) from public;
grant execute on function better_supabase.support_kind_allows(text) to anon, authenticated, service_role;`;
}

/**
 * The built-in check and the raise SQL-language functions call, and
 * `caller_is_principal`, which every approval decision requires.
 */
export function actorWriteFunctions(): string {
  return `
create or replace function better_supabase.actor_may_write()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() is null then true
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      then (select better_supabase.support_session_live())
        and coalesce(auth.jwt() -> 'act' -> 'read_only' = 'false'::jsonb, false)
    when auth.jwt() -> 'act' ->> 'kind' = 'agent'
      then coalesce(auth.jwt() -> 'act' -> 'read_only' = 'false'::jsonb, false)
    when auth.jwt() -> 'act' ->> 'kind' is not null then false
    when auth.jwt() -> 'act' ->> 'session_id' is not null
      and auth.jwt() -> 'act' ->> 'kind' is null then false
    else true
  end
$$;
revoke execute on function better_supabase.actor_may_write() from public;
grant execute on function better_supabase.actor_may_write() to anon, authenticated, service_role;

create or replace function better_supabase.raise_actor_readonly()
returns void
language plpgsql
volatile
set search_path = ''
as $$
begin
  raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
end;
$$;
revoke execute on function better_supabase.raise_actor_readonly() from public;
grant execute on function better_supabase.raise_actor_readonly() to anon, authenticated, service_role;

${CALLER_IS_PRINCIPAL_FUNCTION}`;
}

/** The boolean expression a write checks. The provider template wins, alone. */
function actorMayWriteExpression(layout: BlockSqlLayout): string {
  const template = layout.accessProvider?.functions.actorMayWrite;

  if (template === undefined) {
    return "better_supabase.actor_may_write()";
  }

  const placeholders = templatePlaceholders(template);

  if (placeholders.length > 0) {
    throw new TypeError(
      `authorization.functions.actorMayWrite takes no placeholders, got ${placeholders.map((name) => `{${name}}`).join(", ")}`,
    );
  }

  return fillTemplate("authorization.functions.actorMayWrite", template, {});
}

const BUILTIN_ACTOR_MAY_WRITE = "better_supabase.actor_may_write()";

const BUILTIN_CALL = /(?<!\bfunction\s+)better_supabase\.actor_may_write\(\)/gi;

/** Swaps the built-in for the provider template so a write never calls both. */
function applyProviderCheck(sql: string, expression: string): string {
  if (expression === BUILTIN_ACTOR_MAY_WRITE) {
    return sql;
  }

  return sql.replaceAll(BUILTIN_CALL, `(${expression})`);
}

/**
 * A tenant column matches `act.tenant_id` when a scoped support session set
 * one, and matches every row when the claim is absent. One claim read per
 * statement.
 */
export function supportTenantMatch(columnSql: string): string {
  return `(
    coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
    or (select better_supabase.support_session_live())
  ) and ${columnSql}::text = coalesce((select better_supabase.support_tenant_id()), ${columnSql}::text)`;
}

const WRITE = /\b(insert\s+into|update\s+(?:only\s+)?["a-z_]|delete\s+from)\b/i;

/** Puts the read-only check on user-callable write functions and write policies. */
function deniedTables(layout: BlockSqlLayout): ReadonlySet<string> {
  return supportDenyTables(
    layout.modules?.["impersonation"]?.options?.["kinds"],
  );
}

function bareTable(table: string): string {
  return table.replaceAll('"', "").toLowerCase();
}

export function applyActorWriteGuards(
  sql: string,
  layout: BlockSqlLayout,
): string {
  const expression = actorMayWriteExpression(layout);
  const deny = denyDocument(layout) !== "{}";

  return applyProviderCheck(
    guardPolicies(
      guardApprovals(guardFunctions(sql, expression, deny)),
      expression,
      deny ? deniedTables(layout) : undefined,
    ),
    expression,
  );
}

/**
 * A function a user calls to decide something on someone's behalf: approving,
 * rejecting or signing off a request. An agent or OAuth client acting for the
 * user may prepare such a decision but never make it (ADR 1357). These names
 * are human-only without a marker.
 */
const APPROVAL_FUNCTION = /^(?:decide|approve|reject|sign_off|countersign)_/;

/**
 * The line a module writes right above `create function` when only a person may
 * call that function: it signs, confirms, reviews, pays, posts or refunds in
 * someone's name (ADR 1395). `guardApprovals` adds the check; the marker stays
 * in the file for whoever reads it.
 */
export const HUMAN_ONLY_MARKER = "-- @bsb-human-only";

/** Whether the line right above the statement at `index` is the marker. */
function markedHumanOnly(sql: string, index: number): boolean {
  return sql.slice(0, index).endsWith(`${HUMAN_ONLY_MARKER}\n`);
}

/**
 * Adds the principal check to every approval function a user may call and to
 * every function marked human-only, so a block that adds one refuses a
 * delegated caller by default. A function that already checks
 * (`ACTOR_APPROVAL_FORBIDDEN`) is left as it is. A `language sql` function has
 * no `begin` to put the check after, so marking one is an error.
 */
function guardApprovals(sql: string): string {
  const granted = grantedFunctionNames(sql);
  const start = /create\s+(?:or\s+replace\s+)?function\s+/gi;
  let cursor = 0;
  let out = "";

  for (const match of sql.matchAll(start)) {
    const at = match.index;

    if (at < cursor) {
      continue;
    }

    const tagged = /as\s+(\$[a-zA-Z0-9_]*\$)/i.exec(sql.slice(at));

    if (tagged === null) {
      break;
    }

    const tag = tagged[1] ?? "$$";
    const header = sql.slice(at, at + tagged.index);
    const bodyStart = at + tagged.index + tagged[0].length;
    const bodyEnd = sql.indexOf(tag, bodyStart);

    if (bodyEnd === -1) {
      break;
    }

    out += sql.slice(cursor, bodyStart);
    const name = functionName(header);
    const body = sql.slice(bodyStart, bodyEnd);
    const begin = /\bbegin\b/i.exec(body);
    const marked = markedHumanOnly(sql, at);

    if (marked && begin === null) {
      throw new TypeError(
        `${name ?? "a function"} is marked ${HUMAN_ONLY_MARKER}, which needs a plpgsql body`,
      );
    }

    out +=
      (marked ||
        (name !== undefined &&
          APPROVAL_FUNCTION.test(name) &&
          granted.has(name) &&
          /\bsecurity\s+definer\b/i.test(header))) &&
      !body.includes(ACTOR_APPROVAL_FORBIDDEN) &&
      begin !== null
        ? `${body.slice(0, begin.index + begin[0].length)}
  if not (${SERVICE_CALLER}) and not ${CALLER_IS_PRINCIPAL} then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = '${ACTOR_APPROVAL_FORBIDDEN}';
  end if;${body.slice(begin.index + begin[0].length)}`
        : body;
    cursor = bodyEnd;
  }

  return out + sql.slice(cursor);
}

function blockAt(sql: string, index: number): string | undefined {
  const marks = /^-- @bsb-block ([a-zA-Z0-9-]+)@/gm;
  let block: string | undefined;

  for (const match of sql.matchAll(marks)) {
    if (match.index > index) {
      break;
    }

    block = match[1];
  }

  return block;
}

function kindGuard(expression: string, subjects: readonly string[]): string {
  const checks = subjects.map(
    (subject) => `better_supabase.support_kind_allows(${sqlString(subject)})`,
  );

  return [expression, ...checks].join(" and ");
}

function guardFunctions(
  sql: string,
  expression: string,
  deny: boolean,
): string {
  const granted = grantedFunctionNames(sql);
  let cursor = 0;
  let out = "";
  const start = /create\s+(?:or\s+replace\s+)?function\s+/gi;

  for (const match of sql.matchAll(start)) {
    const at = match.index;

    if (at < cursor) {
      continue;
    }

    const tagged = /as\s+(\$[a-zA-Z0-9_]*\$)/i.exec(sql.slice(at));

    if (tagged === null) {
      break;
    }

    const tag = tagged[1] ?? "$$";
    const headerEnd = at + tagged.index;
    const bodyStart = at + tagged.index + tagged[0].length;
    const bodyEnd = sql.indexOf(tag, bodyStart);

    if (bodyEnd === -1) {
      break;
    }

    out += sql.slice(cursor, bodyStart);
    const header = sql.slice(at, headerEnd);
    const name = functionName(header);
    const body = sql.slice(bodyStart, bodyEnd);

    const guard =
      name !== undefined &&
      granted.has(name) &&
      !WRITE_GUARD_ALLOWLIST.has(name) &&
      /\bsecurity\s+definer\b/i.test(header) &&
      WRITE.test(body) &&
      !body.includes("ACTOR_READ_ONLY") &&
      !body.includes("raise_actor_readonly()");

    const subjects = [name].filter(
      (value): value is string => value !== undefined,
    );

    const block = blockAt(sql, at);

    if (block !== undefined) {
      subjects.push(block);
    }

    out += guard
      ? injectGuard(
          body,
          deny ? kindGuard(expression, subjects) : expression,
          /\blanguage\s+sql\b/i.test(header),
        )
      : body;
    cursor = bodyEnd;
  }

  return out + sql.slice(cursor);
}

function injectGuard(
  body: string,
  expression: string,
  languageSql: boolean,
): string {
  const begin = /\bbegin\b/i.exec(body);

  if (begin !== null) {
    const at = begin.index + begin[0].length;

    return `${body.slice(0, at)}\n  if not (${expression}) then\n    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';\n  end if;${body.slice(at)}`;
  }

  if (!languageSql) {
    return body;
  }

  return `\n  select better_supabase.raise_actor_readonly() where not (${expression});\n${body}`;
}

function functionName(header: string): string | undefined {
  const match =
    /function\s+(?:(?:"[^"]+"|[a-z_][\w$]*)\s*\.\s*)?(?:"([^"]+)"|([a-z_][\w$]*))\s*\(/i.exec(
      header,
    );

  return match?.[1] ?? match?.[2];
}

function grantedFunctionNames(sql: string): Set<string> {
  const names = new Set<string>();

  const grants =
    /grant\s+execute\s+on\s+function\s+((?:"[^"]+"|[a-z_][\w$]*)(?:\s*\.\s*(?:"[^"]+"|[a-z_][\w$]*))?)\s*\([^;]*?\)\s+to\s+([^;]+)/gi;

  for (const match of sql.matchAll(grants)) {
    const roles = match[2] ?? "";

    if (!/\bauthenticated\b/i.test(roles) && !/\banon\b/i.test(roles)) {
      continue;
    }

    const qualified = match[1] ?? "";
    const name = /(?:"([^"]+)"|([a-z_][\w$]*))\s*$/i.exec(qualified);
    const found = name?.[1] ?? name?.[2];

    if (found !== undefined) {
      names.add(found);
    }
  }

  return names;
}

function guardPolicies(
  sql: string,
  expression: string,
  tables?: ReadonlySet<string>,
): string {
  let out = sql;

  for (const read of getPolicies(sql).toReversed()) {
    const { command, roles, table } = read.policy;
    const denied = tables?.has(bareTable(table)) === true;

    const check = denied
      ? kindGuard(expression, [bareTable(table)])
      : expression;

    if (
      (command === "insert" || command === "update" || command === "delete") &&
      roles.includes("authenticated")
    ) {
      const guarded = wrapClause(
        wrapClause(read.statement, "with check", check),
        "using",
        check,
      );

      out = `${out.slice(0, read.span[0])}${guarded}${out.slice(read.span[1])}`;
    }
  }

  return out;
}

function wrapClause(
  statement: string,
  keyword: string,
  expression: string,
): string {
  const re = new RegExp(`\\b${keyword}\\s*\\(`, "i");
  const match = re.exec(statement);

  if (match === null) {
    return statement;
  }

  const open = match.index + match[0].length - 1;
  const close = closingParen(statement, open);

  if (close === -1) {
    return statement;
  }

  const inner = statement.slice(open + 1, close);

  if (inner.includes("actor_may_write(")) {
    return statement;
  }

  return `${statement.slice(0, open + 1)}(${inner}) and (select ${expression})${statement.slice(close)}`;
}

/**
 * `acting_member()`: the member a secret-key writer names in the `x-bsb-actor`
 * request header, for a service caller only. Any other caller gets null, so a
 * user cannot write the header to be recorded as someone else.
 */
export const ACTING_MEMBER: string = `-- The user a service caller acts for, from the x-bsb-actor header. Null for
-- every other caller, so the header cannot be spoofed with a user's token.
-- Only service_role may call it; the security definer functions and triggers
-- that record an actor call it as their owner.
create or replace function better_supabase.acting_member()
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  header text;
begin
  if not (${SERVICE_CALLER}) then
    return null;
  end if;
  header := nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-bsb-actor';
  return case when header ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then header::uuid end;
exception when others then
  return null;
end;
$$;
revoke execute on function better_supabase.acting_member() from public, anon, authenticated;
grant execute on function better_supabase.acting_member() to service_role;`;
