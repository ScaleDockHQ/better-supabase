import type { DoctorContext, FindingInput, Rule, TextFile } from "./rules.ts";

import { isNoDatabase } from "../config.ts";
import { errorText } from "../core/errors.ts";
import { PLATFORM_SCHEMAS } from "../in-stack-diff.ts";
import { getFileFacts, withoutComments } from "../schema-reader/index.ts";
import { declarativeSchemasDir } from "../supabase-config.ts";
import { ident, literal } from "./live.ts";
import { lineAt, pgdeltaToml } from "./pgdelta.ts";

const GENERATED = /^-- @bsb-block(?:-data)? /m;

/**
 * The managed files of the declarative tree. `_custom/` files run only in a
 * hand-written migration, which is where these statements belong.
 */
function managedFiles(context: DoctorContext): readonly TextFile[] {
  const toml = pgdeltaToml(context);

  if (toml === undefined) {
    return [];
  }

  const root = `${declarativeSchemasDir(toml, "pg-delta")}/`;

  // A file a block module writes is better-supabase's to fix, not the app's.
  return (context.sqlFiles ?? []).filter(
    (file) =>
      file.path.startsWith(root) &&
      !file.path.slice(root.length).toLowerCase().startsWith("_custom/") &&
      !GENERATED.test(file.text),
  );
}

/** One finding per match of `pattern` in each managed file. */
function matches(
  context: DoctorContext,
  pattern: RegExp,
  message: (file: string, match: RegExpMatchArray) => string | null,
): FindingInput[] {
  return managedFiles(context).flatMap((file) => {
    const text = withoutComments(file.text);

    return [...text.matchAll(pattern)].flatMap((match) => {
      const body = message(file.path, match);

      return body === null
        ? []
        : [
            {
              message: body,
              target: file.path,
              location: { file: file.path, line: lineAt(text, match.index) },
            },
          ];
    });
  });
}

const VALIDATE = /\balter\s+table\b[^;]*?\bvalidate\s+constraint\s+([\w"$]+)/gi;

const NAME = String.raw`(?:"(?:[^"]|"")+"|[\w$]+)`;

/**
 * A constraint declared with a kind that can be `not valid`: a check, a foreign
 * key or (Postgres 18) a not-null constraint.
 */
const DECLARED_CONSTRAINT = new RegExp(
  String.raw`\bconstraint\s+(${NAME})\s+(?:check|foreign\s+key|not\s+null)\b`,
  "gi",
);

const TABLE_HEAD = new RegExp(
  String.raw`^\s*(?:create\s+(?:(?:global|local)\s+)?(?:temp(?:orary)?\s+|unlogged\s+)?table\s+(?:if\s+not\s+exists\s+)?|alter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?)(${NAME}(?:\s*\.\s*${NAME})?)`,
  "i",
);

const NOT_VALID = /\bnot\s+valid\b/i;

interface Declaration {
  /** `schema.table:constraint`, unquoted, the schema `public` when unwritten. */
  readonly key: string;
  readonly file: string;
  readonly line: number;
  readonly notValid: boolean;
}

/**
 * The end of a constraint clause that starts at `from`: the first comma or
 * closing parenthesis outside parentheses, or the end of the statement.
 */
function clauseEnd(text: string, from: number, end: number): number {
  let depth = 0;

  for (let index = from; index < end; index += 1) {
    const char = text[index];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      if (depth === 0) {
        return index;
      }

      depth -= 1;
    } else if (char === "," && depth === 0) {
      return index;
    }
  }

  return end;
}

/**
 * The check, foreign key and not-null constraints the managed schema files
 * declare by name in `create table` or `alter table ... add constraint`.
 */
function declaredConstraints(context: DoctorContext): Declaration[] {
  return managedFiles(context).flatMap((file) => {
    const text = withoutComments(file.text);

    return [...text.matchAll(DECLARED_CONSTRAINT)].flatMap((match) => {
      const start = text.lastIndexOf(";", match.index) + 1;
      const semicolon = text.indexOf(";", match.index);
      const end = semicolon === -1 ? text.length : semicolon;
      const table = TABLE_HEAD.exec(text.slice(start, match.index))?.[1];

      if (table === undefined) {
        return [];
      }

      const parts = table.split(/\s*\.\s*/u).map(unquote);
      const qualified = parts.length === 1 ? ["public", ...parts] : parts;

      const clause = text.slice(
        match.index,
        clauseEnd(text, match.index + match[0].length, end),
      );

      return [
        {
          key: `${qualified.join(".")}:${unquote(match[1]!)}`,
          file: file.path,
          line: lineAt(text, match.index),
          notValid: NOT_VALID.test(clause),
        },
      ];
    });
  });
}

interface NotValidConstraint {
  readonly schema: string;
  readonly table: string;
  readonly name: string;
}

/**
 * Constraints the database holds as not valid that a managed schema file
 * declares without `not valid`. pg-delta plans the difference as a drop and an
 * add, the same as an explicit `validate constraint` in the file. Silent
 * without a database: a saved snapshot does not record `convalidated`.
 */
async function validatedByDeclaration(
  context: DoctorContext,
): Promise<FindingInput[]> {
  const db = context.database;

  if (db === undefined || "skipped" in db) {
    return [];
  }

  const declared = declaredConstraints(context).filter(
    (declaration) => !declaration.notValid,
  );

  if (declared.length === 0) {
    return [];
  }

  let rows: NotValidConstraint[];

  try {
    rows = await db.query<NotValidConstraint>(
      `select n.nspname as schema, t.relname as table, c.conname as name
from pg_catalog.pg_constraint c
join pg_catalog.pg_class t on t.oid = c.conrelid
join pg_catalog.pg_namespace n on n.oid = t.relnamespace
where c.contype in ('c', 'f', 'n') and not c.convalidated
  and n.nspname not like 'pg\\_%'
  and n.nspname not in (${[...PLATFORM_SCHEMAS].map(literal).join(", ")})
order by 1, 2, 3`,
    );
  } catch (cause) {
    if (isNoDatabase(cause)) {
      return [];
    }

    return [
      {
        message: `Could not read the not valid constraints (${db.describe}): ${errorText(cause)}`,
      },
    ];
  }

  const held = new Map(
    rows.map((row) => [`${row.schema}.${row.table}:${row.name}`, row]),
  );

  return declared.flatMap((declaration) => {
    const row = held.get(declaration.key);

    if (row === undefined) {
      return [];
    }

    const where = `${row.schema}.${row.table}`;

    return [
      {
        message: `The database holds the constraint ${row.name} on ${where} as not valid, but ${declaration.file} declares it without \`not valid\`. A declarative sync plans that as a drop and an add, which validates it under an exclusive lock and leaves the table without the constraint in between (supabase/pg-toolbelt#726). Validate it first in a hand-written migration with \`alter table ${ident(row.schema)}.${ident(row.table)} validate constraint ${ident(row.name)};\`, which keeps writes running, or keep \`not valid\` in the schema file until then.`,
        target: declaration.key,
        object: { kind: "table" as const, schema: row.schema, name: row.table },
        location: { file: declaration.file, line: declaration.line },
      },
    ];
  });
}

const ENUM_RENAME =
  /\balter\s+type\s+([\w."$]+)\s+rename\s+value\s+('(?:[^']|'')*')\s+to\s+('(?:[^']|'')*')/gi;

const COLUMN_STORAGE =
  /\balter\s+table\b[^;]*?\balter\s+(?:column\s+)?([\w"$]+)\s+(set\s+statistics\b|set\s*\(|reset\s*\()|\balter\s+table\b[^;]*?\b(cluster\s+on)\s+([\w"$]+)/gi;

const OWNER =
  /\balter\s+(table|view|materialized\s+view|sequence|function|procedure|type|domain|schema|foreign\s+table)\s+[^;]*?\bowner\s+to\s+("(?:[^"]|"")+"|[\w$]+)|\bcreate\s+schema\s+(?:if\s+not\s+exists\s+)?(?:[\w"$]+\s+)?authorization\s+("(?:[^"]|"")+"|[\w$]+)/gi;

/** Roles that apply the plan on Supabase, so owning by them plans nothing. */
const APPLYING_ROLES = new Set([
  "postgres",
  "current_user",
  "session_user",
  "current_role",
]);

const unquote = (name: string): string =>
  name.startsWith('"')
    ? name.slice(1, -1).replaceAll('""', '"')
    : name.toLowerCase();

/**
 * True when every item of `partial` appears in `full` in the same relative
 * order.
 */
function isSubsequence(
  partial: readonly string[],
  full: readonly string[],
): boolean {
  let index = 0;

  for (const value of full) {
    if (index < partial.length && value === partial[index]) {
      index += 1;
    }
  }

  return index === partial.length;
}

/**
 * Compares enum declarations in pg-delta schema files against the ordered enum
 * labels in the doctor snapshot (live or saved). Accepts an unchanged prefix
 * plus appended labels; flags middle insertions and destructive reorders or
 * removals.
 */
async function enumLabelOrderFindings(
  context: DoctorContext,
): Promise<FindingInput[]> {
  const files = managedFiles(context);

  if (files.length === 0) {
    return [];
  }

  const baseline = new Map<string, readonly string[]>();

  for (const type of context.snapshot.generator.types) {
    if (type.enums.length > 0) {
      baseline.set(`${type.schema}.${type.name}`, type.enums);
    }
  }

  if (baseline.size === 0) {
    return [];
  }

  const findings: FindingInput[] = [];

  for (const file of files) {
    const facts = await getFileFacts(file.text, { path: file.path });

    for (const declared of facts.enums) {
      const existing = baseline.get(declared.name);

      if (existing === undefined) {
        continue;
      }

      const appendedOnly =
        declared.labels.length >= existing.length &&
        existing.every((label, index) => declared.labels[index] === label);

      if (appendedOnly) {
        continue;
      }

      const firstDiff = existing.findIndex(
        (label, index) => declared.labels[index] !== label,
      );

      if (isSubsequence(existing, declared.labels)) {
        const inserted = declared.labels[firstDiff]!;
        const before = existing[firstDiff]!;

        findings.push({
          target: declared.name,
          location: { file: file.path, line: declared.line },
          message: `${file.path} inserts enum label '${inserted}' before '${before}' in ${declared.name}. pg-delta plans \`alter type ${declared.name} add value '${inserted}' before '${before}'\`, which changes enum sort order. Append new labels to the end of the \`create type\` list unless the position is intentional.`,
        });
      } else {
        const declaredSet = new Set(declared.labels);
        const removed = existing.find((label) => !declaredSet.has(label));

        if (removed === undefined) {
          const expected = existing[firstDiff]!;
          const actual = declared.labels[firstDiff]!;

          findings.push({
            target: declared.name,
            location: { file: file.path, line: declared.line },
            message: `${file.path} reorders enum ${declared.name} at '${actual}' (expected '${expected}' from the database baseline). pg-delta plans a destructive type rebuild when existing label order changes. Match the database label order in the \`create type\` list (append new labels at the end) without rewriting applied migrations.`,
          });
        } else {
          findings.push({
            target: declared.name,
            location: { file: file.path, line: declared.line },
            message: `${file.path} removes enum label '${removed}' from ${declared.name}. pg-delta plans a destructive type rebuild when an existing label is removed. Follow the three-step enum removal flow (/docs/cli/db#removing-an-enum-value) or keep '${removed}' in the \`create type\` list.`,
          });
        }
      }
    }
  }

  return findings;
}

/**
 * Rules for schema-file statements that pg-delta plans wrong. Each names the
 * supabase/pg-toolbelt issue that tracks the gap; retire the rule once a
 * pg-delta release with the fix is the minimum the CLI supports.
 */
export const PGDELTA_TRAP_RULES: readonly Rule[] = [
  {
    // Workaround for supabase/pg-toolbelt#726. Retire once pg-delta plans
    // `validate constraint` for a constraint that only loses `not valid`.
    code: "BS735",
    severity: "warning",
    title: "Constraint validated in a schema file",
    description:
      "A schema file under pg-delta runs `alter table ... validate constraint`, or declares a check, foreign key or not-null constraint without `not valid` that the database still holds as not valid. pg-delta compares the end state, and a constraint that changes from not valid to valid is planned as a drop and an add, which rescans the table under an exclusive lock and leaves a window without the constraint (supabase/pg-toolbelt#726). Validate it in a hand-written migration first and keep `not valid` in the schema file until then, or let `doctor --yes` validate a check (BS236). The second case needs a database; saved snapshots skip it.",
    check: async (context) => [
      ...matches(
        context,
        VALIDATE,
        (file, match) =>
          `${file} validates the constraint ${match[1]} in a schema file. pg-delta plans that as a drop and an add of the constraint (supabase/pg-toolbelt#726). Keep \`not valid\` in the schema file and put \`alter table ... validate constraint ${match[1]};\` in a hand-written migration.`,
      ),
      ...(await validatedByDeclaration(context)),
    ],
  },
  {
    // Workaround for supabase/pg-toolbelt#727. Retire once pg-delta plans
    // `alter type ... rename value` for a renamed label.
    code: "BS736",
    severity: "error",
    title: "Enum label renamed in a schema file",
    description:
      "A schema file under pg-delta runs `alter type ... rename value`. pg-delta sees a label removed and another added, and plans a rebuild of the type that fails on apply as soon as a row uses the old label (supabase/pg-toolbelt#727). Change the label in the `create type` list and ship the rename as a hand-written migration with `alter type ... rename value`, so the plan is empty after it.",
    check: (context) =>
      matches(
        context,
        ENUM_RENAME,
        (file, match) =>
          `${file} renames the label ${match[2]} of ${match[1]} to ${match[3]}. pg-delta plans a rename as a type rebuild that fails when a row uses the label (supabase/pg-toolbelt#727). Write the new label in the \`create type\` list and put the \`alter type ${match[1]} rename value ${match[2]} to ${match[3]};\` in a hand-written migration.`,
      ),
  },
  {
    // pg-delta does not model column statistics targets or attribute options,
    // and pg-topo does not order `cluster on` after its index
    // (supabase/pg-toolbelt#332 and #656). Retire once both are modeled.
    code: "BS737",
    severity: "warning",
    title: "Column storage setting in a schema file",
    description:
      "A schema file under pg-delta sets a column statistics target (`alter column ... set statistics`), column attribute options (`alter column ... set (n_distinct = ...)`) or `cluster on`. pg-delta drops statistics targets and attribute options silently, so the diff never ships them (supabase/pg-toolbelt#332), and pg-topo can sort `cluster on` before its index (supabase/pg-toolbelt#656). Put these in a hand-written migration, or in a `_custom/` file with its `-- pgdelta-migration:` line.",
    check: (context) =>
      matches(context, COLUMN_STORAGE, (file, match) =>
        match[3] === undefined
          ? `${file} sets ${match[2]!.replace(/\s*\($/, "").trim()} on the column ${match[1]}. pg-delta drops column statistics targets and attribute options silently (supabase/pg-toolbelt#332), so no migration carries it. Put it in a hand-written migration.`
          : `${file} has \`cluster on ${match[4]}\`. pg-topo can sort it before the index exists (supabase/pg-toolbelt#656). Put it in a hand-written migration.`,
      ),
  },
  {
    // Workaround for supabase/pg-toolbelt#628 (see also #631). Retire once a schema
    // apply for an object owned by another role plans nothing the second time.
    code: "BS738",
    severity: "warning",
    title: "Object owned by another role in a schema file",
    description:
      "A schema file under pg-delta gives a table, view, function, type, sequence or schema to a role other than the one that applies the plan (`owner to` or `create schema ... authorization`). pg-delta keeps the applying role's default privileges on the new object and never gives it back, so the first apply leaves a non-empty plan that re-plans the same grant or revoke every time (supabase/pg-toolbelt#628, #631). Keep objects owned by `postgres`, or set the owner in a hand-written migration.",
    check: (context) =>
      matches(context, OWNER, (file, match) => {
        const role = match[2] ?? match[3]!;

        if (APPLYING_ROLES.has(unquote(role))) {
          return null;
        }

        return `${file} makes ${role} the owner of a ${(match[1] ?? "schema").toLowerCase()}. pg-delta plans a non-empty diff after the first apply of an object owned by another role (supabase/pg-toolbelt#628, #631). Keep it owned by postgres, or change the owner in a hand-written migration.`;
      }),
  },
  {
    code: "BS741",
    severity: "warning",
    title: "Enum label order changed in a schema file",
    description:
      "A declarative schema file under pg-delta declares enum labels in a different order than the database baseline (live or saved snapshot). Appending new labels to the end of `create type ... as enum` keeps existing order. Inserting a new label in the middle emits `alter type ... add value ... before`, changing sort order, while reordering or removing an existing label forces pg-delta to plan a destructive type rebuild (`__pgdelta_replaced`). Align the `create type` list with the database order without rewriting applied migrations.",
    check: (context) => enumLabelOrderFindings(context),
  },
];
