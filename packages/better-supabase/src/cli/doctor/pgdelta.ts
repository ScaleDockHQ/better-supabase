import type { SupabaseConfig } from "../supabase-config.ts";
import type { DoctorContext, FindingInput, Rule, TextFile } from "./rules.ts";

import { partsOf, withoutComments } from "../schema-reader/index.ts";
import { declarativeSchemasDir } from "../supabase-config.ts";
import { workflowOf } from "./shared.ts";

/** `config.toml` when the project runs the pg-delta workflow. */
export function pgdeltaToml(
  context: DoctorContext,
): SupabaseConfig | undefined {
  const toml = context.configToml;

  return toml !== undefined && workflowOf(context) === "pg-delta"
    ? toml
    : undefined;
}

export const lineAt = (text: string, index: number): number =>
  text.slice(0, index).split("\n").length;

/**
 * The declarative schema files pg-delta loads, outside the SQL module files
 * better-supabase writes, when the project diffs with pg-delta.
 */
function pgdeltaSchemaFiles(context: DoctorContext): readonly TextFile[] {
  const toml = pgdeltaToml(context);

  if (toml === undefined) {
    return [];
  }

  const schemas = `${declarativeSchemasDir(toml, "pg-delta")}/`;

  return (context.sqlFiles ?? []).filter(
    (file) =>
      file.path.startsWith(schemas) && !/^-- @bsb-block /m.test(file.text),
  );
}

const BULK_GRANT =
  /\bgrant\b[^;]*?\bon\s+all\s+(tables|routines|functions|procedures|sequences)\s+in\s+schema\s+("?[\w$]+"?(?:\s*,\s*"?[\w$]+"?)*)\s+to\s+([^;]*)/gi;

/** Grantees a bulk grant must not reach: the Data API roles and `public`. */
const API_ROLES = /\b(anon|authenticated|public)\b/i;

/** `do` blocks; group 2 is the body. */
export const DO_BLOCK: RegExp = /\bdo\s+(\$[\w]*\$)([\s\S]*?)\1/gi;

export const CATALOG: RegExp =
  /\b(information_schema\.\w+|(?:pg_catalog\.)?pg_(?:class|tables|views|proc|namespace|attribute|trigger|constraint|index|type|policies|matviews))\b/i;

export const EXECUTES: RegExp = /\b(execute|perform)\b/i;

function bulkGrants(context: DoctorContext): FindingInput[] {
  return pgdeltaSchemaFiles(context).flatMap((file) => {
    const text = withoutComments(file.text);

    return [...text.matchAll(BULK_GRANT)]
      .filter((match) => API_ROLES.test(match[3]!))
      .map((match) => ({
        message: `${file.path} grants on all ${match[1]!.toLowerCase()} in schema ${match[2]} at once. pg-delta gives a bulk grant no dependency position, so it can run after the per-object revokes and open functions and tables to anon and authenticated again. Grant each object by name next to its definition, or set Supabase default privileges (alter default privileges in schema ... grant ...) for objects created later.`,
        target: file.path,
        location: { file: file.path, line: lineAt(text, match.index) },
      }));
  });
}

function catalogLoops(context: DoctorContext): FindingInput[] {
  return pgdeltaSchemaFiles(context).flatMap((file) => {
    const text = withoutComments(file.text);

    return [...text.matchAll(DO_BLOCK)].flatMap((match) => {
      const body = match[2]!;
      const catalog = CATALOG.exec(body);

      if (!catalog || !EXECUTES.test(body)) {
        return [];
      }

      return [
        {
          message: `${file.path} has a do block that reads ${catalog[1]} to create objects. pg-delta runs a do block with no dependency position, before the tables it looks for exist, so it creates nothing and the diff never sees its objects. Write the statements it would generate (one trigger, grant or policy per table) as static SQL, or call a per-table function such as better_supabase.audit('<table>') or track_updated_at('<table>') once per table.`,
          target: file.path,
          location: { file: file.path, line: lineAt(text, match.index) },
        },
      ];
    });
  });
}

const CREATE_EXTENSION =
  /\bcreate\s+extension\s+(?:if\s+not\s+exists\s+)?"?([\w-]+)"?/gi;

const blank = (text: string): string => text.replaceAll(/[^\n]/g, " ");

const blankLiterals = (text: string): string =>
  text.replaceAll(/'(?:[^']|'')*'/g, blank);

/**
 * `text` without comments and with string literals blanked, keeping every
 * offset, so an error message that tells the reader to `create extension`
 * doesn't count as one. A dollar-quoted body is plpgsql text the reader keeps
 * whole, so its line comments go here before its literals are read.
 */
const statements = (text: string): string =>
  partsOf(text)
    .map((part) => {
      switch (part.kind) {
        case "code": {
          return part.text;
        }

        case "comment":
        case "string": {
          return blank(part.text);
        }

        case "dollar": {
          return blankLiterals(part.text.replaceAll(/--[^\n]*/g, blank));
        }

        default: {
          const unreachable: never = part.kind;

          return unreachable;
        }
      }
    })
    .join("");

/**
 * Extensions a pg-delta schema file creates, SQL module files included, that no
 * migration creates. pg-delta can leave an extension that owns its own schema
 * (`pgmq`) out of the generated migration.
 */
function missingExtensions(context: DoctorContext): FindingInput[] {
  const toml = pgdeltaToml(context);

  if (toml === undefined) {
    return [];
  }

  const schemas = `${declarativeSchemasDir(toml, "pg-delta")}/`;
  const files = context.sqlFiles ?? [];

  const migrations = files.filter((file) =>
    file.path.startsWith(`${toml.dir}/migrations/`),
  );

  if (migrations.length === 0) {
    return [];
  }

  const created = new Set(
    migrations.flatMap((file) =>
      [...statements(file.text).matchAll(CREATE_EXTENSION)].map((match) =>
        match[1]!.toLowerCase(),
      ),
    ),
  );

  const seen = new Set<string>();

  return files
    .filter((file) => file.path.startsWith(schemas))
    .flatMap((file) => {
      const text = statements(file.text);

      return [...text.matchAll(CREATE_EXTENSION)].flatMap((match) => {
        const name = match[1]!.toLowerCase();

        if (created.has(name) || seen.has(name)) {
          return [];
        }

        seen.add(name);
        const module = /^-- @bsb-block /m.test(file.text);

        return [
          {
            message: `${file.path} creates the extension ${name}, but no migration creates it. pg-delta can leave an extension that owns its own schema out of the generated migration, and a database built from the migrations then lacks it. ${module ? "Run `better-supabase upgrade`: it writes the extension into a migration that runs before the schema migration." : `Add \`create extension if not exists ${name};\` to a migration that runs before the one that uses it.`}`,
            target: file.path,
            location: { file: file.path, line: lineAt(text, match.index) },
          },
        ];
      });
    });
}

const PGDELTA_PACKAGES = ["@supabase/pg-delta", "@supabase/pg-topo"] as const;

/**
 * The pg-delta packages the project lists itself. better-supabase depends on
 * both at an exact version, so a second entry writes the version twice and can
 * install a second copy.
 */
function ownCopies(context: DoctorContext): FindingInput[] {
  const listed = new Set(context.listedDependencies);
  const own = PGDELTA_PACKAGES.filter((name) => listed.has(name));

  if (own.length === 0) {
    return [];
  }

  return [
    {
      message: `package.json lists ${own.join(" and ")}, which better-supabase installs as ${own.length === 1 ? "a dependency" : "dependencies"} at an exact version. A second entry can install a second copy that plans a different migration than \`better-supabase db diff\`. Remove ${own.length === 1 ? "it" : "them"}: pnpm remove ${own.join(" ")}`,
      target: own.join(", "),
    },
  ];
}

/**
 * The project's own copies of the pg-delta packages, and statements in
 * declarative schema files that pg-delta can't order.
 */
export const PGDELTA_RULES: readonly Rule[] = [
  {
    code: "BS709",
    severity: "warning",
    title: "Own copy of a pg-delta package",
    description:
      "`package.json` lists `@supabase/pg-delta` or `@supabase/pg-topo`. better-supabase depends on both at an exact version, because the migration `db diff` plans depends on it. A second entry writes the version twice and can install a second copy. Remove it. BS239, which reported the two packages as missing, is retired.",
    check: ownCopies,
  },
  {
    // Workaround for supabase/pg-toolbelt#689 (see also #595): pg-topo sorts a
    // bulk grant after the per-object revokes. Supabase closed the fixes that
    // reorder the statements as not planned (PR #702, supabase/pg-toolbelt#704)
    // and means to report a sync that widens access instead. Retire BS317 once
    // a pinned release reports this case, also for a new object.
    code: "BS317",
    severity: "warning",
    title: "Bulk grant in a pg-delta schema file",
    description:
      "A `grant ... on all tables|routines|sequences in schema ... to anon|authenticated|public` statement in `supabase/schemas` under pg-delta. pg-delta can't place it after the objects it covers or before the revokes that narrow them, so it can re-open functions and tables to `anon` and `authenticated`.",
    check: bulkGrants,
  },
  {
    code: "BS318",
    severity: "warning",
    title: "Catalog loop in a pg-delta schema file",
    description:
      "A `do` block in `supabase/schemas` under pg-delta that reads the catalog (`information_schema`, `pg_class`, ...) to create objects. pg-delta runs it before the tables exist, so it creates nothing.",
    check: catalogLoops,
  },
  {
    code: "BS321",
    severity: "warning",
    title: "Extension missing from the migrations under pg-delta",
    description:
      "A `create extension` in `supabase/schemas` (a SQL module's file included) under pg-delta that no migration repeats. pg-delta can leave an extension that owns its own schema, such as `pgmq`, out of the generated migration.",
    check: missingExtensions,
  },
];
