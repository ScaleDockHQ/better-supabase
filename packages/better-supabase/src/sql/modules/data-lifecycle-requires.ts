import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail } from "../shared.ts";
import { tableGlobs } from "../text-edit.ts";
import { autoTablesOf } from "./data-lifecycle-auto-tables.ts";
import { entries } from "./data-lifecycle-entries.ts";

const WHERE = "blocks.data-lifecycle.options.exportRequires";

const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/u;

const KEY = /^[A-Za-z0-9_.:-]{1,200}$/u;

/** One `options.exportRequires` entry: a `schema.table` and its read key. */
interface Required {
  readonly name: string;
  readonly permission: string;
}

/**
 * `options.exportRequires`: `{ "schema.table": "permission key" }`. An
 * organization export leaves out a table whose key its requester doesn't hold
 * in the organization. Each table must be one organization exports read: an
 * explicit entry, or with `autoTables` a table in its schemas that `exclude`
 * keeps and, when the schema files are read, one they create.
 */
function exportRequiresOf(
  ctx: BlockSqlContext,
  declared: readonly string[] | undefined,
): readonly Required[] {
  const option = ctx.option("exportRequires");

  if (option === undefined) {
    return [];
  }

  if (typeof option !== "object" || option === null || Array.isArray(option)) {
    throw new TypeError(
      `${WHERE} must be an object of table names to permission keys`,
    );
  }

  const list: Required[] = [];

  for (const [key, value] of Object.entries(option)) {
    const parts = key.split(".");

    if (parts.length > 2 || !parts.every((part) => IDENT.test(part))) {
      throw new TypeError(
        `${WHERE}: "${key}" must be "table" or "schema.table"`,
      );
    }

    if (typeof value !== "string" || !KEY.test(value)) {
      throw new TypeError(`${WHERE}.${key} must be a permission key`);
    }

    list.push({
      name: parts.length === 2 ? key : `public.${key}`,
      permission: value,
    });
  }

  const known = new Set(
    entries(ctx)
      .filter((entry) => entry.subject === "organization")
      .map((entry) => entry.name),
  );

  const auto = autoTablesOf(ctx);
  const excluded = tableGlobs(auto?.exclude ?? []);
  const created = declared === undefined ? undefined : new Set(declared);

  for (const entry of list) {
    if (known.has(entry.name)) {
      continue;
    }

    const [schema = ""] = entry.name.split(".");

    if (
      auto?.tenant === undefined ||
      !auto.schemas.includes(schema) ||
      excluded.some((pattern) => pattern.test(entry.name))
    ) {
      throw new TypeError(
        `${WHERE}: ${entry.name} is not a table organization exports read`,
      );
    }

    if (created !== undefined && !created.has(entry.name)) {
      throw new TypeError(
        `${WHERE}: ${entry.name} is not a table the schema files create`,
      );
    }
  }

  if (
    list.length > 0 &&
    ((ctx.modules.permissions?.model === "custom" &&
      ctx.modules.permissions.functions?.canUser === undefined) ||
      ctx.providerCallerOnly === true)
  ) {
    throw new TypeError(
      `${WHERE} checks the export's requester, so it needs an access model that answers for other users (blocks.permissions.functions.canUser, or the provider's idsWithFor and isPlatformFor)`,
    );
  }

  return list;
}

/** The SQL `options.exportRequires` adds to the export functions. */
export interface ExportRequiresSql {
  /** True when export row `row` must leave out table `name`. */
  readonly blocked: (row: string, name: string) => string;
  /** The `[{ table, permission }]` export row `row` leaves out, as jsonb. */
  readonly skipped: (row: string, tables: string) => string;
  /** Refuses table `name` of export row `row` in `data_export_rows`. */
  readonly refuse: (row: string, name: string) => string;
}

/** `exportRequiresOf` as SQL over an exports row. */
export function exportRequiresSql(
  ctx: BlockSqlContext,
  columns: {
    readonly subject: (row: string) => string;
    readonly tenant: string;
    readonly requestedBy: string;
  },
  declared?: readonly string[],
): ExportRequiresSql | undefined {
  const list = exportRequiresOf(ctx, declared);

  if (list.length === 0) {
    return undefined;
  }

  const values = list
    .map(
      (entry) => `(${sqlString(entry.name)}, ${sqlString(entry.permission)})`,
    )
    .join(", ");

  const missing = (row: string, name: string): string =>
    `(select r.permission from (values ${values}) as r(name, permission)
      where r.name = ${name} and ${columns.subject(row)} = 'organization'
        and not (${row}.${columns.requestedBy} is not null and ${ctx.scope.canUser(`${row}.${columns.requestedBy}`, `${row}.${columns.tenant}`, "r.permission")})
      limit 1)`;

  return {
    blocked: (row, name) => `(${missing(row, name)} is not null)`,
    skipped: (row, tables) => `(
    select coalesce(jsonb_agg(jsonb_build_object('table', t.name, 'permission', ${missing(row, "t.name")}) order by t.name), '[]'::jsonb)
    from ${tables} t
    where t.subject = ${columns.subject(row)} and t.exported and to_regclass(t.tbl) is not null and ${missing(row, "t.name")} is not null
  )`,
    refuse: (row, name) => `
  if ${missing(row, name)} is not null then
    ${fail("DATA_EXPORT_TABLE_FORBIDDEN", "The requester may not export this table")}
  end if;`,
  };
}
