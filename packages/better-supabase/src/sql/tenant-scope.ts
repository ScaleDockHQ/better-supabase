import type { BlockSqlContext } from "./context.ts";
import type { Policy, PolicyCommand } from "./policy.ts";

import { sqlString } from "../core/template.ts";
import {
  policy as buildPolicy,
  getGrants,
  getPolicies,
  renderPolicy,
} from "./policy.ts";
import { withoutComments } from "./text-edit.ts";

/**
 * The restrictive policy that keeps each organization's rows apart (ADR 0099).
 * Postgres combines permissive policies with `or`, so any permissive policy the
 * app adds would widen a block's; a restrictive one is combined with `and`, so
 * no permissive policy reaches past it.
 */
export const TENANT_SCOPE_POLICY = "bsb_tenant_scope";

/** The commands the tenant scope covers, one restrictive policy each (ADR 0104). */
export type ScopeCommand = "select" | "insert" | "update" | "delete";

/** The expressions a block's permissive policies grant for one command. */
export interface Branches {
  readonly using: readonly string[];
  readonly check: readonly string[];
}

export interface TenantScopeTarget {
  /** The table, qualified and quoted as the module writes it. */
  readonly target: string;
  /** The tenant column, quoted. */
  readonly column: string;
  /** The set-returning call of the caller's organizations. */
  readonly members: string;
  /**
   * What the block's own permissive policies grant on the table, per command.
   * They may reach rows outside the caller's organizations (guests, platform
   * staff, invitees, a user's own rows, anonymous readers).
   */
  readonly by?: Partial<Record<ScopeCommand, Branches>>;
  /**
   * Database roles the scope lets through (`tenantScope.exemptRoles`), such as
   * `supabase_auth_admin`, which reads without `auth.uid()`.
   */
  readonly exempt?: readonly string[];
}

/** The exempt roles, deduplicated and sorted. */
function exemptNames(roles: readonly string[] | undefined): string[] {
  return roles === undefined ? [] : [...new Set(roles)].toSorted();
}

/** The `current_user = any(...)` branch for the exempt roles, or none. */
function exemptBranch(roles: readonly string[] | undefined): string[] {
  const names = exemptNames(roles);

  return names.length === 0
    ? []
    : [
        `current_user = any (array[${names.map(sqlString).join(", ")}]::name[])`,
      ];
}

const QUALIFIED_CALL = /"?([a-z_]\w*)"?\s*\.\s*"?([a-z_]\w*)"?\s*\(/gi;

const SYSTEM_SCHEMAS: ReadonlySet<string> = new Set([
  "auth",
  "extensions",
  "pg_catalog",
  "realtime",
  "storage",
  "vault",
]);

/**
 * `grant execute` to the exempt roles on the functions the scope clauses call.
 * Postgres checks `execute` on every function of a policy when it starts the
 * query, before `or` skips a branch, so an exempt role without the grant fails
 * with `permission denied` instead of passing.
 */
function exemptGrants(
  clauses: readonly string[],
  roles: readonly string[],
): string {
  const calls = new Map<string, readonly [string, string]>();

  for (const text of clauses) {
    for (const [, schema = "", name = ""] of text.matchAll(QUALIFIED_CALL)) {
      if (!SYSTEM_SCHEMAS.has(schema.toLowerCase())) {
        calls.set(`${schema}.${name}`, [schema, name]);
      }
    }
  }

  if (calls.size === 0) {
    return "";
  }

  const pairs = [...calls.values()]
    .map(([schema, name]) => `(${sqlString(schema)}, ${sqlString(name)})`)
    .join(", ");

  return `
-- The exempt roles still need execute on the functions the scope calls.
do $$
declare
  v_fn regprocedure;
  v_role text;
begin
  for v_fn in
    select p.oid::regprocedure from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where (n.nspname::text, p.proname::text) in (${pairs})
  loop
    foreach v_role in array array[${roles.map(sqlString).join(", ")}] loop
      if exists (select 1 from pg_catalog.pg_roles where rolname = v_role) then
        begin
          execute format('grant execute on function %s to %I', v_fn, v_role);
        exception when insufficient_privilege then null;
        end;
      end if;
    end loop;
  end loop;
end $$;`;
}

function stripOuterParens(expr: string): string {
  let text = expr.trim();

  while (text.startsWith("(") && text.endsWith(")")) {
    let depth = 0;
    let inString = false;
    let wrapsAll = true;

    for (let i = 0; i < text.length; i += 1) {
      const ch = text[i];

      if (inString) {
        if (ch === "'" && text[i + 1] === "'") {
          i += 1;
        } else if (ch === "'") {
          inString = false;
        }

        continue;
      }

      if (ch === "'") {
        inString = true;
      } else if (ch === "(") {
        depth += 1;
      } else if (ch === ")") {
        depth -= 1;

        if (depth === 0 && i < text.length - 1) {
          wrapsAll = false;
          break;
        }
      }
    }

    if (!wrapsAll || depth !== 0) {
      break;
    }

    text = text.slice(1, -1).trim();
  }

  return text;
}

function splitTopLevelKeyword(expr: string, keyword: "and" | "or"): string[] {
  const parts: string[] = [];
  const lower = expr.toLowerCase();
  const len = keyword.length;
  let depth = 0;
  let inString = false;
  let start = 0;

  for (let i = 0; i < expr.length; i += 1) {
    const ch = expr[i];

    if (inString) {
      if (ch === "'" && expr[i + 1] === "'") {
        i += 1;
      } else if (ch === "'") {
        inString = false;
      }

      continue;
    }

    if (ch === "'") {
      inString = true;
      continue;
    }

    if (ch === "(") {
      depth += 1;
      continue;
    }

    if (ch === ")") {
      depth -= 1;
      continue;
    }

    if (
      depth === 0 &&
      lower.startsWith(keyword, i) &&
      (i === 0 || !/[a-z0-9_"]/i.test(expr[i - 1] ?? "")) &&
      (i + len === expr.length || !/[a-z0-9_"]/i.test(expr[i + len] ?? ""))
    ) {
      parts.push(expr.slice(start, i).trim());
      start = i + len;
      i += len - 1;
    }
  }

  parts.push(expr.slice(start).trim());

  return parts;
}

function normalizeScopeExpr(expr: string): string {
  return stripOuterParens(expr)
    .replaceAll(/\s+/g, " ")
    .replaceAll(/[=]\s*any\s*\(\s*array\s*\(\s*select\b/gi, "in (select")
    .replaceAll(/\)\s*\)\s*$/g, ")");
}

function isTenantScopePredicate(expr: string, column: string): boolean {
  const text = stripOuterParens(expr);

  if (!text.startsWith(column)) {
    return false;
  }

  const tail = text.slice(column.length).trim();

  if (/^in\s*\(\s*select\b/i.test(tail)) {
    const open = tail.indexOf("(");

    return (
      open !== -1 && stripOuterParens(tail.slice(open)) !== tail.slice(open)
    );
  }

  if (/^=\s*any\s*\(\s*array\s*\(\s*select\b/i.test(tail)) {
    const open = tail.indexOf("(");

    return (
      open !== -1 && stripOuterParens(tail.slice(open)) !== tail.slice(open)
    );
  }

  return false;
}

function simplifyEntry(
  entry: string,
  column: string,
  baseNorm: string,
): string[] {
  const trimmed = entry.trim();

  if (trimmed === "") {
    return [];
  }

  const orParts = splitTopLevelKeyword(stripOuterParens(trimmed), "or");
  let changed = false;
  const result: string[] = [];

  for (const part of orParts) {
    const unwrapped = stripOuterParens(part);
    const andParts = splitTopLevelKeyword(unwrapped, "and");

    if (andParts.length > 1) {
      const scopeConjunct = andParts.find((conjunct) =>
        isTenantScopePredicate(conjunct, column),
      );

      if (scopeConjunct !== undefined) {
        changed = true;

        if (normalizeScopeExpr(scopeConjunct) !== baseNorm) {
          result.push(scopeConjunct);
        }

        continue;
      }
    }

    if (normalizeScopeExpr(unwrapped) === baseNorm) {
      changed = true;
      continue;
    }

    result.push(part);
  }

  if (!changed) {
    return [trimmed];
  }

  return result;
}

function clause(
  base: string,
  extra: readonly string[],
  column: string,
): string {
  const baseNorm = normalizeScopeExpr(base);
  const seen = new Set<string>([baseNorm]);
  const rest: string[] = [];

  for (const entry of extra) {
    for (const simplified of simplifyEntry(entry, column, baseNorm)) {
      const norm = normalizeScopeExpr(simplified);

      if (simplified !== "" && !seen.has(norm)) {
        seen.add(norm);
        rest.push(simplified);
      }
    }
  }

  return rest.length === 0
    ? base
    : `\n    ${[base, ...rest.map((entry) => `(${entry})`)].join("\n    or ")}\n  `;
}

const SCOPE_COMMANDS: readonly ScopeCommand[] = [
  "select",
  "insert",
  "update",
  "delete",
];

/** The name of the tenant scope policy for one command. */
function tenantScopeName(command: ScopeCommand): string {
  return `${TENANT_SCOPE_POLICY}_${command}`;
}

/** Every name the tenant scope policies of a table carry. */
export const TENANT_SCOPE_NAMES: readonly string[] =
  SCOPE_COMMANDS.map(tenantScopeName);

/**
 * `drop policy` and `create policy` for the table's tenant scope: one
 * restrictive policy per command, `to public`, so no role reaches past it and a
 * branch one command grants never satisfies another (ADR 0104). The earlier
 * `for all` policy is dropped first.
 */
export function tenantScopePolicy(table: TenantScopeTarget): string {
  const base = `${table.column} in (select ${table.members})`;
  const exempt = exemptBranch(table.exempt);

  const make = (
    command: ScopeCommand,
  ): { readonly policy: string; readonly clauses: readonly string[] } => {
    const branch = table.by?.[command];

    const using = clause(
      base,
      [...(branch?.using ?? []), ...exempt],
      table.column,
    );

    const check = clause(
      base,
      [...(branch?.check ?? []), ...exempt],
      table.column,
    );

    return {
      clauses: [
        ...(command === "insert" ? [] : [using]),
        ...(command === "insert" || command === "update" ? [check] : []),
      ],
      policy: renderPolicy(
        buildPolicy({
          table: table.target,
          name: tenantScopeName(command),
          command,
          permissive: false,
          roles: ["public"],
          using: command === "insert" ? null : using,
          check: command === "insert" || command === "update" ? check : null,
        }),
        { target: table.target },
      ),
    };
  };

  const roles = exemptNames(table.exempt);
  const built = SCOPE_COMMANDS.map(make);

  const clauses = [base, ...built.flatMap((item) => item.clauses)];

  return [
    ...built.map((item) => item.policy),
    ...(roles.length === 0 ? [] : [exemptGrants(clauses, roles)]),
  ].join("\n");
}

/** `schema.table` without quotes or spacing, for comparing table names. */
function tableKey(name: string): string {
  return name.replaceAll(/\s+/g, "").replaceAll('"', "").toLowerCase();
}

/**
 * The tables the SQL grants a privilege on to `anon`, `authenticated` or
 * `public`.
 */
function grantedTables(sql: string): ReadonlySet<string> {
  return new Set(
    getGrants(sql)
      .filter((grant) =>
        grant.roles.some(
          (role) =>
            role === "authenticated" || role === "public" || role === "anon",
        ),
      )
      .map((grant) => grant.table),
  );
}

const reachesClients = (entry: Policy): boolean =>
  entry.roles.some(
    (role) => role === "authenticated" || role === "public" || role === "anon",
  );

const COVERS: Record<ScopeCommand, readonly PolicyCommand[]> = {
  select: ["select", "all"],
  insert: ["insert", "all"],
  update: ["update", "all"],
  delete: ["delete", "all"],
};

/**
 * The expressions a restrictive tenant scope must let through, per command, so
 * the block's own permissive policies keep working: `using` of the policies
 * that read, update or delete, and `with check` of those that insert or update
 * (an update or insert without one checks its `using`).
 */
function grantedBy(
  policies: readonly Policy[],
): Partial<Record<ScopeCommand, Branches>> {
  const by: Partial<Record<ScopeCommand, Branches>> = {};

  for (const command of SCOPE_COMMANDS) {
    const own = policies.filter((entry) =>
      COVERS[command].includes(entry.command),
    );

    by[command] = {
      using: own.flatMap((entry) =>
        entry.using === null ? [] : [entry.using],
      ),
      check: own.flatMap((entry) => {
        const checked = entry.check ?? entry.using;

        return checked === null ? [] : [checked];
      }),
    };
  }

  return by;
}

/**
 * `sql` with a restrictive tenant scope policy on each tenant-scoped table the
 * module grants to `authenticated` or writes a permissive policy for it on. A
 * table is tenant-scoped when its spec names a `lifecycle.tenant` column. Each
 * policy lets through the caller's organizations and whatever the block's own
 * permissive policies on the table grant, so it narrows only what other
 * permissive policies, such as the app's, would add. Service-only tables get
 * none: without a grant to `authenticated`, no policy reaches them.
 */
export function applyTenantScope(sql: string, ctx: BlockSqlContext): string {
  if (ctx.scope.kind !== "tenant") {
    return sql;
  }

  const source = withoutComments(sql);
  const policies = getPolicies(source).map((read) => read.policy);
  const granted = grantedTables(source);
  const statements: string[] = [];
  const targets: string[] = [];

  for (const [logical, spec] of Object.entries(ctx.names.tables)) {
    const tenant = spec.lifecycle?.tenant;

    if (
      tenant === undefined ||
      ctx.appViews.includes(logical) ||
      !ctx.hasTable(logical) ||
      !ctx.has(logical, tenant)
    ) {
      continue;
    }

    const name = ctx.tableName(logical);
    const key = tableKey(`${name.schema}.${name.name}`);

    const own = policies.filter(
      (policy) =>
        policy.table === key && policy.permissive && reachesClients(policy),
    );

    if (source.includes(ctx.table(logical))) {
      targets.push(ctx.table(logical));
    }

    if (own.length === 0 && !granted.has(key)) {
      continue;
    }

    statements.push(
      tenantScopePolicy({
        target: ctx.table(logical),
        column: ctx.col(logical, tenant),
        members: ctx.scope.members(),
        by: grantedBy(own),
        exempt: ctx.config.tenantScopeExempt,
      }),
    );
  }

  if (targets.length === 0) {
    return sql;
  }

  const scope =
    statements.length === 0
      ? ""
      : `

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
${statements.join("\n")}`;

  return `${sql.trimEnd()}${scope}
`;
}

/** A `create policy` `to authenticated` on `table`. */
export function authenticatedPolicy(
  table: string,
  name: string,
  command: PolicyCommand,
  spec: { using?: string; check?: string },
): string {
  return renderPolicy(
    buildPolicy({ table, name, command, roles: ["authenticated"], ...spec }),
    { target: table },
  );
}
