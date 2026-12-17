import type { BlockSqlLayout } from "../../sql/index.ts";
import type { CompiledPack, PackSource } from "./packs.ts";
import type { SyncedTable, TablesInput } from "./tables.ts";

import { moduleContext, rolesGranting, SQL_MODULES } from "../../sql/index.ts";
import { selectPolicies } from "./packs.ts";
import {
  active,
  ident,
  membershipsTable,
  membershipTenant,
  propertyName,
  qualifiedIdent,
  roleSetTable,
  sqlText,
  streamedFrom,
  tablesOf,
  yamlString,
} from "./tables.ts";

/** What a pack compiles against: the rendered files and the config. */
export interface PackStreamsInput extends TablesInput {
  /** The layout the blocks render with, which names a pack's tables. */
  readonly layout?: BlockSqlLayout;
  /** The installed block instances (`config.blockNames`). */
  readonly installed?: readonly string[];
}

/**
 * The organizations where the signed-in user holds one of `roles`, for a pack
 * stream: an active membership with the role, or a role in the role set table
 * of an active membership.
 */
function packReaders(
  input: PackStreamsInput,
  roles: readonly string[],
): string | undefined {
  const memberships = membershipsTable(input, "memberships");

  if (memberships === undefined) {
    return undefined;
  }

  const [table, columns] = memberships;
  const tenant = membershipTenant(columns, "memberships");

  const matches =
    roles.length === 0
      ? "FALSE"
      : roles.map((role) => `role = ${sqlText(role)}`).join(" OR ");

  const activeMembers = `SELECT ${ident(tenant)} FROM ${qualifiedIdent(table)} WHERE user_id = auth.user_id()${active(columns)}`;
  const roleSet = roleSetTable(input, "memberships");

  if (roleSet === undefined) {
    return `${activeMembers} AND (${matches})`;
  }

  const setTenant = membershipTenant(roleSet[1], "the role set table");

  return `SELECT ${ident(setTenant)} FROM ${qualifiedIdent(roleSet[0])} WHERE user_id = auth.user_id() AND (${matches}) AND ${ident(setTenant)} IN (${activeMembers})`;
}

/** What `compilePack` reads about the app, from the rendered block files. */
export function packSource(input: PackStreamsInput): PackSource {
  const layout = input.layout ?? {};
  const installed = input.installed ?? [];

  const policies = selectPolicies(
    input.files.flatMap((file) =>
      file.kind === "schema" ? [file.contents] : [],
    ),
  );

  return {
    table: (instance, block, table) => {
      const names = SQL_MODULES[block]?.names?.tables[table];

      if (names === undefined) {
        return `the ${block} block has no table ${table}`;
      }

      if (!installed.includes(instance)) {
        return `the block instance ${instance} is not installed; add it to blocks or set the table's instance`;
      }

      const ctx = moduleContext(block, layout, installed, instance);

      if (!ctx.hasTable(table)) {
        return `the ${instance} instance maps ${table} to no table`;
      }

      const { schema, name } = ctx.tableName(table);
      const qualified = `${schema}.${name}`;
      const types = tablesOf(input, instance).get(qualified);

      if (types === undefined) {
        return `the rendered ${instance} files create no ${qualified}`;
      }

      // A column of the block's names that the options leave out isn't in the
      // rendered table.
      return {
        qualified,
        columns: new Map(
          Object.keys(names.columns).flatMap((column) => {
            const db = ctx.has(table, column)
              ? ctx.colName(table, column)
              : undefined;

            return db !== undefined && types.has(db)
              ? [[column, db] as const]
              : [];
          }),
        ),
        types,
      };
    },
    policies: (qualified) =>
      policies.get(qualified) ?? { permissive: [], restrictive: [] },
    readers: (instance, block, key) => {
      const roles = rolesGranting(block, layout, installed, instance, key);

      return roles === undefined ? undefined : packReaders(input, roles);
    },
    members: (instance, block, check) => {
      const ctx = moduleContext(block, layout, installed, instance);
      const tables = Object.entries(SQL_MODULES[block]?.names?.tables ?? {});

      for (const [table, { membership }] of tables) {
        if (
          membership === undefined ||
          !ctx.hasTable(table) ||
          ctx.fnName(membership.check) !== check
        ) {
          continue;
        }

        const { schema, name } = ctx.tableName(table);

        return `SELECT ${ident(ctx.colName(table, membership.parent))} FROM ${qualifiedIdent(`${schema}.${name}`)} WHERE ${ident(ctx.colName(table, membership.user))} = auth.user_id()`;
      }

      return;
    },
  };
}

/** The synced tables of a compiled pack, one stream for all of them. */
export function packTables(pack: CompiledPack): SyncedTable[] {
  return pack.tables.map((table) =>
    streamedFrom(
      {
        qualified: table.qualified,
        name: table.name,
        stream: pack.name,
        query: table.query,
        columns: table.columns,
      },
      undefined,
    ),
  );
}

export function packYaml(
  pack: CompiledPack,
  tables: readonly SyncedTable[],
): string[] {
  const entries = Object.entries(pack.with);

  return [
    `  ${pack.name}:`,
    ...(pack.parameters.length === 0 ? ["    auto_subscribe: true"] : []),
    ...(entries.length === 0
      ? []
      : [
          "    with:",
          ...entries.map(
            ([name, query]) => `      ${name}: ${yamlString(query)}`,
          ),
        ]),
    "    queries:",
    ...tables.map((table) => `      - ${yamlString(table.query)}`),
  ];
}

/** `packTables`: each pack table's SQLite table and logical columns. */
export function packTablesModule(packs: readonly CompiledPack[]): string[] {
  if (packs.length === 0) {
    return [];
  }

  const lines = packs.flatMap((pack) => [
    `  ${pack.name}: {`,
    ...pack.tables.map((table) => {
      const columns = [...table.logical]
        .filter(([, column]) => table.columns.has(column))
        .map(
          ([logical, column]) =>
            `${propertyName(logical)}: ${JSON.stringify(column)}`,
        );

      return `    ${table.key}: { table: ${JSON.stringify(table.name)}, columns: { ${columns.join(", ")} } },`;
    }),
    "  },",
  ]);

  return [
    "/** The tables of each offline pack, for `packRoutes`. */",
    "export const packTables = {",
    ...lines,
    "} as const;",
    "",
  ];
}
