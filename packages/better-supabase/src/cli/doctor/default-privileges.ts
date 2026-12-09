import type { CatalogTable } from "../introspect/types.ts";
import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { withoutComments } from "../schema-reader/index.ts";
import { RECORD_LEAK_RULES } from "./record-leaks.ts";
import {
  deniesAll,
  exposed,
  exposedSchemas,
  qualified,
  tableObject,
} from "./shared.ts";

/** The Data API roles whose access Supabase grants by default today. */
const API_ROLES = ["anon", "authenticated"] as const;

type ApiRole = (typeof API_ROLES)[number];

type ObjectKind = "tables" | "functions";

/**
 * A `grant ... on ... to ...` or `alter default privileges ... grant`
 * statement.
 */
interface GrantStatement {
  /** What the statement names after `on`, lowercase and without quotes. */
  readonly target: string;
  /** Grantees, lowercase. */
  readonly roles: ReadonlySet<string>;
  /**
   * For `alter default privileges`: the schemas it names, or `undefined` for
   * all.
   */
  readonly defaults?: { readonly schemas: readonly string[] | undefined };
}

const GRANT =
  /\bgrant\s+(?:(?!\bon\b)[^;])*?\bon\s+((?:(?!\bto\b)[^;])+?)\s+to\s+([^;]+?)(?:\s+with\s+grant\s+option|\s+granted\s+by\s+[^;]+)?\s*;/gi;

const DEFAULTS =
  /\balter\s+default\s+privileges\b([^;]*?)\bgrant\s+(?:(?!\bon\b)[^;])*?\bon\s+(tables|functions|routines)\s+to\s+([^;]+?)(?:\s+with\s+grant\s+option)?\s*;/gi;

const plain = (text: string): string =>
  text.replaceAll('"', "").replaceAll(/\s+/g, " ").trim().toLowerCase();

const rolesOf = (text: string): ReadonlySet<string> =>
  new Set(plain(text).split(/\s*,\s*/));

/** Every grant the project's schema files and migrations write. */
function grantStatements(context: DoctorContext): GrantStatement[] {
  return (context.sqlFiles ?? []).flatMap((file) => {
    const text = withoutComments(file.text);

    const defaults = [...text.matchAll(DEFAULTS)].map(
      (match): GrantStatement => {
        const schemas = /\bin\s+schema\s+(.+)$/i.exec(match[1]!.trim())?.[1];

        return {
          target: `all ${match[2]!.toLowerCase()}`,
          roles: rolesOf(match[3]!),
          defaults: {
            schemas: schemas === undefined ? undefined : [...rolesOf(schemas)],
          },
        };
      },
    );

    const grants = [...text.matchAll(GRANT)]
      .filter(
        (match) =>
          !/\balter\s+default\s+privileges\b/i.test(
            text.slice(text.lastIndexOf(";", match.index) + 1, match.index),
          ),
      )
      .map((match): GrantStatement => ({
        target: plain(match[1]!),
        roles: rolesOf(match[2]!),
      }));

    return [...defaults, ...grants];
  });
}

const escape = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/**
 * Whether a statement grants `role` access to `schema.name` by name, by an `all
 * ... in schema` grant, or through the project's own default privileges.
 */
function grantedExplicitly(
  statements: readonly GrantStatement[],
  kind: ObjectKind,
  schema: string,
  name: string,
  role: ApiRole,
): boolean {
  const named = new RegExp(
    String.raw`(?:^|[\s,])(?:${escape(schema)}\.)?${escape(name)}(?=$|[\s,(])`,
  );

  const all =
    kind === "tables"
      ? /^all tables in schema (.+)$/
      : /^all (?:functions|routines) in schema (.+)$/;

  return statements.some((statement) => {
    if (!statement.roles.has(role) && !statement.roles.has("public")) {
      return false;
    }

    if (statement.defaults !== undefined) {
      const covers =
        kind === "tables"
          ? statement.target === "all tables"
          : statement.target !== "all tables";

      return (
        covers &&
        (statement.defaults.schemas === undefined ||
          statement.defaults.schemas.includes(schema))
      );
    }

    const bulk = all.exec(statement.target)?.[1];

    if (bulk !== undefined) {
      return rolesOf(bulk).has(schema);
    }

    const target =
      kind === "functions"
        ? statement.target.replace(/^(?:function|routine|procedure)\s+/, "")
        : statement.target.replace(/^table\s+/, "");

    if (
      kind === "functions"
        ? !/^(?:function|routine|procedure)\s/.test(statement.target)
        : /^(?:function|routine|procedure|schema|sequence|all)\s/.test(
            statement.target,
          )
    ) {
      return false;
    }

    return named.test(target);
  });
}

/** The Data API roles that hold a privilege on `table`. */
const tableRoles = (table: CatalogTable): ApiRole[] =>
  API_ROLES.filter((role) =>
    table.grants.some(
      (grant) => grant.role === role && grant.privileges.length > 0,
    ),
  );

const HELP =
  "Supabase is moving new objects in `public` to opt-in Data API exposure, so a table or function that reaches the API only through the default privileges stops answering once the project, or a new branch of it, starts without them.";

function defaultPrivilegeFindings(context: DoctorContext): FindingInput[] {
  if ((context.sqlFiles ?? []).length === 0) {
    return [];
  }

  const statements = grantStatements(context);

  const tables = exposed(context).flatMap((table): FindingInput[] => {
    const missing = tableRoles(table).filter(
      (role) =>
        !grantedExplicitly(
          statements,
          "tables",
          table.schema,
          table.name,
          role,
        ),
    );

    if (missing.length === 0) {
      return [];
    }

    const what = table.kind === "view" ? "view" : "table";

    return [
      {
        message: `${missing.join(" and ")} reach ${what} ${qualified(table)} only through default privileges: no schema file or migration grants it to them. ${HELP} Grant what the API needs next to its definition, for example: grant select on ${qualified(table)} to ${missing.join(", ")};`,
        target: qualified(table),
        object: tableObject(table),
      },
    ];
  });

  const schemas = exposedSchemas(context);

  const functions = (context.snapshot.extras.functionInventory ?? [])
    .filter((fn) => schemas.includes(fn.schema) && !fn.trigger)
    .flatMap((fn): FindingInput[] => {
      const missing = API_ROLES.filter(
        (role) =>
          fn.execute.includes(role) &&
          !grantedExplicitly(statements, "functions", fn.schema, fn.name, role),
      );

      if (missing.length === 0) {
        return [];
      }

      const signature = `${fn.schema}.${fn.name}(${fn.signature})`;

      return [
        {
          message: `${missing.join(" and ")} may execute ${signature} only through default privileges: no schema file or migration grants it to them. ${HELP} Grant it explicitly (grant execute on function ${signature} to ${missing.join(", ")};), or revoke it from public, anon and authenticated when only the server calls it.`,
          target: signature,
          object: { kind: "function", schema: fn.schema, name: fn.name },
        },
      ];
    });

  return [...tables, ...functions];
}

/** Whether `role` holds any privilege on `table`, on the table or a column. */
const holdsPrivilege = (table: CatalogTable, role: ApiRole): boolean =>
  table.grants.some(
    (grant) =>
      (grant.role === role || grant.role === "PUBLIC") &&
      grant.privileges.length > 0,
  ) ||
  (table.columnGrants ?? []).some(
    (grant) =>
      (grant.role === role || grant.role === "PUBLIC") &&
      grant.privileges.length > 0,
  );

/**
 * Tables with row level security whose permissive policies name `anon` or
 * `authenticated`, while that role holds no privilege on the table. Postgres
 * checks the grant before it runs a policy, so the request fails with `42501`.
 */
function ungrantedPolicyFindings(context: DoctorContext): FindingInput[] {
  return exposed(context).flatMap((table): FindingInput[] => {
    if (table.kind !== "table" || !table.rls) {
      return [];
    }

    const named = new Set(
      table.policies
        .filter((policy) => policy.permissive && !deniesAll(policy))
        .flatMap((policy) => policy.roles),
    );

    const missing = API_ROLES.filter(
      (role) => named.has(role) && !holdsPrivilege(table, role),
    );

    if (missing.length === 0) {
      return [];
    }

    return [
      {
        message: `${qualified(table)} has row level security and a policy for ${missing.join(" and ")}, but ${missing.length === 1 ? "that role holds" : "those roles hold"} no grant on it. Postgres checks the grant before the policy, so the Data API answers with a permission error, and Supabase no longer grants new tables in \`public\` to the API roles by default. Grant what the policy allows next to the table, for example: grant select on ${qualified(table)} to ${missing.join(", ")};`,
        target: qualified(table),
        object: tableObject(table),
      },
    ];
  });
}

export const DEFAULT_PRIVILEGE_RULES: readonly Rule[] = [
  {
    code: "BS118",
    severity: "warning",
    title: "Data API access through default privileges",
    description:
      "A table, view or function in an exposed schema (`[api] schemas`) that `anon` or `authenticated` reach, while no file in `supabase/schemas` or `supabase/migrations` grants it to them: not by name, not with `grant ... on all ... in schema`, and not through the project's own `alter default privileges`. The access comes from Supabase's default privileges, or from Postgres's default `execute` for `public` on functions. Supabase is moving new objects in `public` to opt-in Data API exposure, so the object stops answering the API on a project or branch created without those defaults. Grant each object explicitly next to its definition. Needs the project's SQL files; trigger functions are skipped.",
    check: defaultPrivilegeFindings,
  },
  {
    code: "BS126",
    severity: "warning",
    title: "Policy for a role with no Data API grant",
    description:
      "A table in an exposed schema (`[api] schemas`) with row level security and a permissive policy that names `anon` or `authenticated`, while that role holds no table or column privilege on it, directly or through `PUBLIC`. Postgres checks the grant before the policy, so the request fails with a permission error and the policy never runs. Supabase stopped granting new tables in `public` to the API roles by default on 2026-04-28, so a table created without its own grants answers no API request. Grant what the policy allows next to the table. Policies for `public` and denial policies are skipped.",
    check: ungrantedPolicyFindings,
  },
  // A function authenticated may run that tells a foreign record from a missing one.
  ...RECORD_LEAK_RULES,
];
