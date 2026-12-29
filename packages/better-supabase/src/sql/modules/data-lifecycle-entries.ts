import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { BLOCK_MANIFESTS } from "../block-manifest-sql.ts";
import { columnRef } from "../shared.ts";
import { exportOmits } from "./data-lifecycle-control.ts";

/** An app table in `options.tables`: its user and tenant columns. */
export interface LifecycleTable {
  /** The column holding the user id, for user exports. */
  readonly user?: string;
  /** The tenant column, for organization exports and the purge. */
  readonly tenant?: string;
  /** Delete its tenant rows in the purge. Default true. */
  readonly purge?: boolean;
  readonly omit?: readonly string[];
  readonly export?: boolean;
}

/** One table an export reads or the purge clears. */
interface Entry {
  readonly subject: "user" | "organization";
  /** `schema.table`, unquoted, for file names. */
  readonly name: string;
  /** Quoted, for `to_regclass`. */
  readonly table: string;
  /** Unquoted, for `%I`. */
  readonly column: string;
  readonly purge: boolean;
  readonly omit: readonly string[];
  readonly export: boolean;
}

/** A Storage bucket id: Supabase allows 1 to 100 characters. */
const BUCKET = /^[a-z0-9][a-z0-9_.-]{0,99}$/;

const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/;

function unquoted(ctx: BlockSqlContext, logical: string): string {
  const { schema, name } = ctx.tableName(logical);

  return `${schema}.${name}`;
}

/** The tables each installed module contributes, as its manifest declares them. */
function moduleEntries(ctx: BlockSqlContext): readonly Entry[] {
  const list: Entry[] = [];
  const modules = ctx.installedModules.map((module) => ctx.of(module));

  for (const subject of ["user", "organization"] as const) {
    for (const of of modules) {
      for (const [logical, spec] of Object.entries(of.names.tables)) {
        const column =
          subject === "user" ? spec.lifecycle?.user : spec.lifecycle?.tenant;

        if (column === undefined) {
          continue;
        }

        if (!of.hasTable(logical) || !of.has(logical, column)) {
          continue;
        }

        list.push({
          subject,
          name: unquoted(of, logical),
          table: of.table(logical),
          column: of.col(logical, column).replaceAll('"', ""),
          purge: spec.lifecycle?.purge !== false,
          export: spec.lifecycle?.export !== false,
          omit: exportOmits(spec.lifecycle)
            .filter((name) => of.has(logical, name))
            .map((name) => of.col(logical, name).replaceAll('"', "")),
        });
      }
    }
  }

  return list;
}

/** The app's own tables, from `options.tables`. */
export function appEntries(ctx: BlockSqlContext): readonly Entry[] {
  const where = "blocks.data-lifecycle.options.tables";
  const option = ctx.option("tables");

  if (option === undefined || option === "auto") {
    return [];
  }

  const configured: Entry[] = [];

  if (typeof option !== "object" || option === null || Array.isArray(option)) {
    throw new TypeError(
      `${where} must be an object of table names to { user, tenant, purge }`,
    );
  }

  for (const [key, value] of Object.entries(option)) {
    const parts = key.split(".");

    if (parts.length > 2 || !parts.every((part) => IDENT.test(part))) {
      throw new TypeError(
        `${where}: "${key}" must be "table" or "schema.table"`,
      );
    }

    const [schema = "public", table = key] =
      parts.length === 2 ? parts : ["public", key];

    if (typeof value !== "object" || value === null || Array.isArray(value)) {
      throw new TypeError(`${where}.${key} must be an object`);
    }

    // SAFETY: an object, and each field is checked below.
    const config = value as LifecycleTable;

    for (const column of [config.user, config.tenant]) {
      if (
        column !== undefined &&
        (typeof column !== "string" || !IDENT.test(column))
      ) {
        throw new TypeError(
          `${where}.${key}: column names must be lowercase identifiers`,
        );
      }
    }

    const omit: unknown = config.omit ?? [];

    if (
      !Array.isArray(omit) ||
      !omit.every((name) => typeof name === "string" && IDENT.test(name))
    ) {
      throw new TypeError(
        `${where}.${key}.omit must be a list of lowercase column names`,
      );
    }

    if (config.export !== undefined && typeof config.export !== "boolean") {
      throw new TypeError(`${where}.${key}.export must be true or false`);
    }

    // An entry that names neither column is a tenant table, in `sql.tenantColumn`.
    const tenant =
      config.user === undefined && config.tenant === undefined
        ? ctx.tenantColumn
        : config.tenant;

    if (config.user === undefined && tenant === undefined) {
      throw new TypeError(`${where}.${key} needs a user or a tenant column`);
    }

    const base = {
      name: `${schema}.${table}`,
      table: `${sqlIdent(schema)}.${sqlIdent(table)}`,
      purge: config.purge !== false,
      export: config.export !== false,
      omit: omit.filter((name) => typeof name === "string"),
    };

    if (config.user !== undefined) {
      configured.push({ ...base, subject: "user", column: config.user });
    }

    if (tenant !== undefined) {
      configured.push({ ...base, subject: "organization", column: tenant });
    }
  }

  return configured;
}

/**
 * Every table exports and the purge read. An `options.tables` entry replaces a
 * module's entry for the same table.
 */
export function entries(ctx: BlockSqlContext): readonly Entry[] {
  const app = appEntries(ctx);
  const replaced = new Set(app.map((entry) => entry.name));

  return [
    ...moduleEntries(ctx).filter((entry) => !replaced.has(entry.name)),
    ...app,
  ];
}

/**
 * The rows `data_lifecycle_tables()` returns: what each block's manifest
 * declares, users first and the blocks others reference first, then the app's
 * tables.
 */
export function lifecycleRowsSql(ctx: BlockSqlContext): string {
  const app = appEntries(ctx);
  const names = [...new Set(app.map((entry) => sqlString(entry.name)))];

  const values = app
    .map(
      (entry) =>
        `(${sqlString(entry.subject)}, ${sqlString(entry.name)}, ${sqlString(entry.table)}, ${sqlString(entry.column)}, ${String(entry.purge)}, ${entry.omit.length === 0 ? "'{}'::text[]" : `array[${entry.omit.map(sqlString).join(", ")}]::text[]`}, ${String(entry.export)})`,
    )
    .join(",\n    ");

  const blocks = `select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join ${BLOCK_MANIFESTS} with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key${
      names.length === 0
        ? ""
        : `
      and t.value ->> 'name' not in (${names.join(", ")})`
    }
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)`;

  return app.length === 0
    ? blocks
    : `${blocks}
  union all select * from (values
    ${values}
  ) as t(subject, name, tbl, col, purge, omit, exported)`;
}

export function bucketOf(ctx: BlockSqlContext): string {
  const bucket = ctx.text("bucket", "data-exports");

  if (!BUCKET.test(bucket)) {
    throw new TypeError(
      "blocks.data-lifecycle.options.bucket must be 1 to 100 lowercase letters, digits, dots, dashes or underscores",
    );
  }

  return bucket;
}

/**
 * The tenant's own row the purge deletes last: `options.tenantRow`
 * (`schema.table.column`, `false` for none), else the organizations module's
 * table, else the table the access contract disables tenants in.
 */
export function tenantRowOf(
  ctx: BlockSqlContext,
): { readonly table: string; readonly key: string } | undefined {
  const configured = ctx.option("tenantRow");

  if (configured === false) {
    return undefined;
  }

  if (configured !== undefined) {
    if (typeof configured !== "string") {
      throw new TypeError(
        'blocks.data-lifecycle.options.tenantRow must be "schema.table.column" or false',
      );
    }

    const ref = columnRef(
      "blocks.data-lifecycle.options.tenantRow",
      configured,
    );

    return { table: ref.table, key: ref.column };
  }

  if (ctx.installed("organizations")) {
    const organizations = ctx.of("organizations");

    return {
      table: organizations.table("organizations"),
      key: organizations.col("organizations", "id"),
    };
  }

  const disable = disabling(ctx);

  return disable ? { table: disable.table, key: disable.key } : undefined;
}

/** The statement that disables a tenant, from the access contract. */
export function disabling(
  ctx: BlockSqlContext,
): { table: string; key: string; column: string } | undefined {
  const configured = ctx.modules.permissions?.disabled?.tenant;

  if (typeof configured === "string") {
    const ref = columnRef("blocks.permissions.disabled.tenant", configured);

    return { table: ref.table, key: '"id"', column: ref.column };
  }

  if (configured) {
    if (configured.disabledAt === undefined) {
      return undefined;
    }

    return {
      table: configured.table
        .split(".")
        .map((part) => sqlIdent(part))
        .join("."),
      key: sqlIdent(configured.id),
      column: sqlIdent(configured.disabledAt),
    };
  }

  if (!ctx.installed("organizations")) {
    return undefined;
  }

  const organizations = ctx.of("organizations");

  if (
    !organizations.owns("organizations") ||
    !organizations.has("organizations", "disabledAt")
  ) {
    return undefined;
  }

  return {
    table: organizations.table("organizations"),
    key: organizations.col("organizations", "id"),
    column: organizations.col("organizations", "disabledAt"),
  };
}
