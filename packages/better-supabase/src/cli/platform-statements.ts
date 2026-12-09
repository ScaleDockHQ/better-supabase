/**
 * Statements the in-stack plan invents because pg-delta's co-located shadow is
 * a bare `create database` on the stack's cluster: it does not start from the
 * baseline a Supabase database starts with (the default privileges Supabase
 * sets and the extensions it preinstalls), so that baseline reads as a change
 * (ADR 1325). The upstream issues are supabase/pg-toolbelt#739 (the co-located
 * shadow can't reproduce the platform baseline) and supabase/cli#8041 (the
 * CLI's declarative shadow for pg-delta library callers). The refusal and
 * `--allow-platform-statements` can go once a library caller can get a shadow
 * with the platform baseline.
 */

/** The part of a pg-delta `StableId` the check reads. */
export interface SubjectLike {
  readonly kind: string;
  readonly name?: string;
  readonly schema?: string | null;
  readonly target?: SubjectLike;
}

/** The part of a pg-delta `Action` the check reads. */
export interface PlatformActionLike {
  readonly sql: string;
  readonly verb: "create" | "alter" | "drop";
  readonly subject: SubjectLike;
}

export type PlatformKind = "default privileges" | "default grant" | "extension";

export interface PlatformStatement {
  readonly kind: PlatformKind;
  readonly sql: string;
}

/** The statement as the migration writes it: trimmed, ending in `;`. */
function statementSql(sql: string): string {
  const trimmed = sql.trim();

  return trimmed.endsWith(";") ? trimmed : `${trimmed};`;
}

/** The schema a grant's object lives in, or the schema itself. */
function grantSchema(target: SubjectLike | undefined): string | undefined {
  if (target === undefined) {
    return undefined;
  }

  if (target.kind === "schema") {
    return target.name;
  }

  return target.schema ?? undefined;
}

function kindOf(
  action: PlatformActionLike,
  grantSchemas: ReadonlySet<string>,
): PlatformKind | undefined {
  const { subject } = action;

  if (subject.kind === "defaultPrivilege") {
    return "default privileges";
  }

  if (subject.kind === "extension" && action.verb === "drop") {
    return "extension";
  }

  const schema =
    subject.kind === "acl" ? grantSchema(subject.target) : undefined;

  return schema !== undefined && grantSchemas.has(schema)
    ? "default grant"
    : undefined;
}

/**
 * The plan's statements the shadow is known to invent: every default privilege
 * change, every extension drop, and every grant or revoke in a schema whose
 * create-time grants pg-delta's profile says the load database injects
 * (`assumedDefaultGrants`), which the co-located shadow does not. An extension
 * drop is never narrowed by whether the files name the extension: a file that
 * stopped naming it plans the same drop as a preinstalled one, so the two
 * cannot be told apart.
 */
export function platformStatements(
  actions: readonly PlatformActionLike[],
  grantSchemas: ReadonlySet<string>,
): readonly PlatformStatement[] {
  return actions.flatMap((action) => {
    const kind = kindOf(action, grantSchemas);

    return kind === undefined ? [] : [{ kind, sql: statementSql(action.sql) }];
  });
}

const LABELS: Readonly<Record<PlatformKind, string>> = {
  "default privileges": "default privilege change(s)",
  "default grant": "grant(s) or revoke(s) on objects that get default grants",
  extension: "extension drop(s)",
};

const SHOWN = 3;

/** One line per kind: the count, then the first few statements. */
export function platformSummary(
  statements: readonly PlatformStatement[],
): readonly string[] {
  const kinds: readonly PlatformKind[] = [
    "default privileges",
    "default grant",
    "extension",
  ];

  return kinds.flatMap((kind) => {
    const found = statements.filter((statement) => statement.kind === kind);

    if (found.length === 0) {
      return [];
    }

    const rest = found.length - SHOWN;

    return [
      `  ${String(found.length)} ${LABELS[kind]}:`,
      ...found
        .slice(0, SHOWN)
        .map((statement) => `    ${firstLine(statement.sql)}`),
      ...(rest > 0 ? [`    and ${String(rest)} more`] : []),
    ];
  });
}

const firstLine = (sql: string): string => sql.split("\n")[0] ?? "";

/**
 * Where the limitation and the upstream issues are written down. The refusal
 * and `--allow-platform-statements` can go once a library caller can get a
 * shadow with the platform baseline.
 */
const BASELINE_DOCS =
  "See https://bettersupabase.com/docs/cli/db#the-shadow-baseline and the upstream issues https://github.com/supabase/pg-toolbelt/issues/739 and https://github.com/supabase/cli/issues/8041.";

/** Why the statements appear, for the refusal and the failed shadow load. */
export const BASELINE_REASON =
  "pg-delta builds the in-stack shadow with `create database ... template template0` on the stack's cluster, so it does not start from the baseline a Supabase database starts with: the default privileges Supabase sets and the extensions it preinstalls (uuid-ossp, pgcrypto and others) are missing there, and they read as changes.";

/** What to use until the shadow starts from that baseline. */
export const BASELINE_ADVICE: string = `Until it does, write migrations with \`supabase db schema declarative sync\` (or \`supabase db diff\`), whose shadow starts from the Supabase image. ${BASELINE_DOCS}`;
