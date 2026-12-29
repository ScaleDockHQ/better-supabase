import type { BlockSqlContext } from "./context.ts";
import type { BlockSqlLayout } from "./module-types.ts";

import { sqlIdent, sqlString } from "../core/template.ts";
import { manifestFunctionName } from "./block-manifest-sql.ts";
import { rendersOwnInstance } from "./instance-names.ts";
import { registeredModule } from "./module-context.ts";
import {
  exportOmits,
  isControlTable,
} from "./modules/data-lifecycle-control.ts";
import { ownOperationKeys } from "./modules/permissions-own-keys.ts";

/**
 * One table of a block as the shared lifecycle functions read it. A value that
 * equals its default is left out, so an entry shows what is special about the
 * table.
 */
export interface ManifestTable {
  /** `schema.table`, unquoted: the file name in an export. */
  readonly name: string;
  /** Quoted, for `to_regclass`. */
  readonly table: string;
  /** The user column a user export filters on, unquoted. */
  readonly user?: string;
  /** The tenant column organization exports and the purge filter on. */
  readonly tenant?: string;
  /** `false` when the purge leaves the table alone. */
  readonly purge?: false;
  /** `false` when exports leave the table out. */
  readonly export?: false;
  /** `false` when a restore never writes the table. */
  readonly restore?: false;
  /** Columns every export leaves out. */
  readonly omit?: readonly string[];
  /** The columns that attach a row to one record. */
  readonly record?: {
    readonly type: string;
    readonly id: string;
    readonly tenant?: string;
  };
  /** Credential columns, with the user column they are revoked for. */
  readonly credentials?: readonly {
    readonly column: string;
    readonly user?: string;
  }[];
}

/**
 * What one block declares to the functions every block shares: the tables
 * exports, restores and the purge read, and the permission key per operation.
 * It lives in the block's own SQL file as `block_manifest_<block>()`, so adding
 * a block never rewrites a function another block's file holds. Each instance
 * of a block writes its own file, and so its own manifest.
 */
export interface BlockManifest {
  /** The block, or the name the app installs another instance of it under. */
  readonly block: string;
  /**
   * How deep the block sits in the `requires` graph. The purge clears deeper
   * blocks first, because their tables reference the shallower ones.
   */
  readonly level: number;
  readonly tables?: readonly ManifestTable[];
  /** Action to permission key. */
  readonly operations?: Readonly<Record<string, string>>;
}

const unquoted = (name: string): string => name.replaceAll('"', "");

/**
 * Whether a file under the block's own name holds its permission keys. A block
 * in `custom` mode or installed only under other names has none.
 */
export function writesManifest(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): boolean {
  return ctx.mode !== "custom" && rendersOwnInstance(ctx.module, layout);
}

const levels = new WeakMap<object, number>();

/** The longest `requires` chain below a block. */
function levelOf(name: string, path: readonly string[] = []): number {
  const module = registeredModule(name);

  if (module === undefined || path.includes(name)) {
    return 0;
  }

  const known = levels.get(module);

  if (known !== undefined) {
    return known;
  }

  const level = Math.max(
    0,
    ...module.requires.map((each) => 1 + levelOf(each, [...path, name])),
  );

  levels.set(module, level);

  return level;
}

/**
 * Whether a table the module creates leaves its subject columns out: a
 * feature-gated column stays mapped even when the module doesn't create it.
 */
function unusedSubject(
  of: BlockSqlContext,
  logical: string,
  unused: ((ctx: BlockSqlContext) => readonly string[]) | undefined,
): boolean {
  if (unused === undefined || !of.owns(logical)) {
    return false;
  }

  const columns = unused(of);

  return columns.includes("subjectType") || columns.includes("subjectId");
}

function recordOf(
  of: BlockSqlContext,
  logical: string,
): ManifestTable["record"] | undefined {
  const spec = of.names.tables[logical]!;
  const lifecycle = spec.lifecycle;

  const has = (column: string): boolean =>
    Object.hasOwn(spec.columns, column) && of.has(logical, column);

  if (
    lifecycle === undefined ||
    lifecycle.export === false ||
    !has("subjectType") ||
    !has("subjectId") ||
    unusedSubject(of, logical, spec.app?.unused)
  ) {
    return undefined;
  }

  const { tenant } = lifecycle;

  return {
    type: unquoted(of.col(logical, "subjectType")),
    id: unquoted(of.col(logical, "subjectId")),
    ...(tenant !== undefined && has(tenant)
      ? { tenant: unquoted(of.col(logical, tenant)) }
      : {}),
  };
}

function credentialsOf(
  of: BlockSqlContext,
  logical: string,
): ManifestTable["credentials"] | undefined {
  const lifecycle = of.names.tables[logical]!.lifecycle;

  if (lifecycle?.credentials === undefined) {
    return undefined;
  }

  const user =
    lifecycle.credentialSubject === "user" &&
    lifecycle.user !== undefined &&
    of.has(logical, lifecycle.user)
      ? unquoted(of.col(logical, lifecycle.user))
      : undefined;

  if (lifecycle.credentialSubject === "user" && user === undefined) {
    throw new TypeError(
      `${of.module}.${logical}: credentialSubject "user" needs a lifecycle user column`,
    );
  }

  const columns = lifecycle.credentials
    .filter((column) => of.has(logical, column))
    .map((column) => ({
      column: unquoted(of.col(logical, column)),
      ...(user === undefined ? {} : { user }),
    }));

  return columns.length === 0 ? undefined : columns;
}

/** The tables of one block that any shared lifecycle function reads. */
export function manifestTables(of: BlockSqlContext): readonly ManifestTable[] {
  return Object.entries(of.names.tables).flatMap(
    ([logical, spec]): readonly ManifestTable[] => {
      const { lifecycle } = spec;

      if (lifecycle === undefined || !of.hasTable(logical)) {
        return [];
      }

      const column = (name: string | undefined): string | undefined =>
        name !== undefined && of.has(logical, name)
          ? unquoted(of.col(logical, name))
          : undefined;

      const { schema, name } = of.tableName(logical);
      const user = column(lifecycle.user);
      const tenant = column(lifecycle.tenant);
      const record = recordOf(of, logical);
      const credentials = credentialsOf(of, logical);

      const omit = exportOmits(lifecycle)
        .filter((each) => of.has(logical, each))
        .map((each) => unquoted(of.col(logical, each)));

      if (
        user === undefined &&
        tenant === undefined &&
        record === undefined &&
        credentials === undefined &&
        omit.length === 0
      ) {
        return [];
      }

      return [
        {
          name: `${schema}.${name}`,
          table: of.table(logical),
          ...(user === undefined ? {} : { user }),
          ...(tenant === undefined ? {} : { tenant }),
          ...(lifecycle.purge === false ? { purge: false } : {}),
          ...(lifecycle.export === false ? { export: false } : {}),
          ...(isControlTable(of.module, logical) ? { restore: false } : {}),
          ...(omit.length === 0 ? {} : { omit }),
          ...(record === undefined ? {} : { record }),
          ...(credentials === undefined ? {} : { credentials }),
        },
      ];
    },
  );
}

/**
 * The manifest of the instance `ctx` renders, or undefined when it adds
 * nothing.
 */
function blockManifest(
  ctx: BlockSqlContext,
  installed: readonly string[],
): BlockManifest | undefined {
  const tables = installed.includes("data-lifecycle")
    ? manifestTables(ctx)
    : [];

  // Operations are named after the block, so only its own instance has them.
  const operations =
    installed.includes("permissions") && ctx.instance === ctx.module
      ? ownOperationKeys(ctx)
      : {};

  if (tables.length === 0 && Object.keys(operations).length === 0) {
    return undefined;
  }

  return {
    block: ctx.instance,
    level: levelOf(ctx.module),
    ...(tables.length === 0 ? {} : { tables }),
    ...(Object.keys(operations).length === 0 ? {} : { operations }),
  };
}

/** One JSON value per line for the entries a reviewer reads in a diff. */
export function manifestJson(manifest: BlockManifest): string {
  const { tables, ...rest } = manifest;

  if (tables === undefined) {
    return JSON.stringify(rest);
  }

  const rows = tables.map((table) => `  ${JSON.stringify(table)}`).join(",\n");

  return `${JSON.stringify(rest).slice(0, -1)},"tables":[\n${rows}\n]}`;
}

/**
 * `block_manifest_<instance>()`, in the instance's own file. Empty when no
 * shared function reads anything from it.
 */
export function blockManifestSql(
  ctx: BlockSqlContext,
  installed: readonly string[],
): string {
  const manifest = blockManifest(ctx, installed);

  if (manifest === undefined) {
    return "";
  }

  const name = `better_supabase.${sqlIdent(manifestFunctionName(ctx.instance))}`;

  return `
-- What ${ctx.instance} declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function ${name}()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select ${sqlString(manifestJson(manifest))}::jsonb
$$;
revoke execute on function ${name}() from public, anon, authenticated;
grant execute on function ${name}() to service_role;
`;
}

/**
 * The manifests of `custom` instances, which write no file of their own, for
 * `block_manifests()` to hold itself. Empty in most projects.
 */
export function unwrittenManifests(
  ctx: BlockSqlContext,
): readonly BlockManifest[] {
  return ctx.everyInstance().flatMap((of) => {
    const tables = of.mode === "custom" ? manifestTables(of) : [];

    return tables.length === 0
      ? []
      : [{ block: of.instance, level: levelOf(of.module), tables }];
  });
}
