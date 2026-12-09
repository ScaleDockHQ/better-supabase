import type { AnyBlocksConfig } from "../config/index.ts";
import type { BlockSqlContext, BlockSqlLayout } from "../sql/index.ts";

import {
  isMemoized,
  memoized,
  moduleBodyCached,
  moduleContext,
  renderKey,
  SQL_MODULES,
} from "../sql/index.ts";
import { qualified } from "../sql/text-edit.ts";
import { hasValueEntry } from "../sql/value-maps.ts";
import { computedWrites } from "./plpgsql-text-writes.ts";
import { primeStatements } from "./schema-reader/index.ts";
import {
  declaredColumnTypes,
  declaredEnums,
  declaredTableColumns,
  primeSchemaTexts,
} from "./sql-facts.ts";

/**
 * A table of the app's that a module reads and writes (one `ownTables` lists,
 * or a subject table it writes columns of), with the columns it uses.
 */
export interface AdoptedTable {
  readonly module: string;
  readonly logical: string;
  readonly schema: string;
  readonly table: string;
  /** Logical column to the physical column the module's SQL names. */
  readonly columns: Readonly<Record<string, string>>;
  /**
   * Logical text columns a module writes a computed value into without
   * `ctx.cast`, so the app's column must take a text value: an enum there
   * fails. Columns written only with string literals are left out.
   */
  readonly textColumns: readonly string[];
}

const rendered = (render: () => string | undefined): string => {
  try {
    return render() ?? "";
  } catch {
    return "";
  }
};

/** A map of sets as `[key, [member, ...]]` pairs, which a store can hold. */
type WriteEntries = readonly (readonly [string, readonly string[]])[];

const isWriteEntries = (value: unknown): value is WriteEntries =>
  Array.isArray(value) &&
  value.every(
    (entry) =>
      Array.isArray(entry) &&
      typeof entry[0] === "string" &&
      Array.isArray(entry[1]),
  );

const entriesOf = (
  writes: ReadonlyMap<string, ReadonlySet<string>>,
): WriteEntries => [...writes].map(([key, set]) => [key, [...set]] as const);

const writesOf = (
  entries: WriteEntries,
): ReadonlyMap<string, ReadonlySet<string>> =>
  new Map(entries.map(([key, members]) => [key, new Set(members)]));

/** The default render of a module, the text its managed columns come from. */
const defaultText = (name: string): string =>
  rendered(() => SQL_MODULES[name]?.sql);

/**
 * The modules whose default render can write into `module`'s tables: itself and
 * the modules that require or integrate it, the only ones whose context can
 * name its tables. `tests/cli/adopted-columns.test.ts` checks that no other
 * module's default render writes into them.
 */
export function defaultWritersOf(module: string): readonly string[] {
  return Object.values(SQL_MODULES)
    .filter((other) => {
      const named = new Set([
        ...other.requires,
        ...(other.providerRequires ?? []),
        ...(other.integrates ?? []),
        ...(other.dependencies?.({}) ?? []),
      ]);

      return other.name === module || named.has(module) || named.has("*");
    })
    .map((other) => other.name);
}

/** The writes of one module's default render, kept per module. */
const moduleWrites = (name: string): WriteEntries =>
  memoized("module-writes", [name], isWriteEntries, () =>
    entriesOf(computedWrites([defaultText(name)])),
  );

const configured = new Map<string, readonly string[]>();

/**
 * Every configured module's body, the text the writes on app tables come from.
 * The adoption check runs once per layout a command builds, so the bodies are
 * kept for the command, by the layout they render.
 */
const configuredTexts = (
  modules: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>> | undefined,
  subjects: BlockSqlLayout["subjects"],
): readonly string[] => {
  const layout = {
    modules,
    ...(ownTables === undefined ? {} : { ownTables }),
    ...(subjects === undefined ? {} : { subjects }),
  };

  const key = renderKey(Object.keys(modules), layout, "adoption");
  const known = key === undefined ? undefined : configured.get(key);

  if (known !== undefined) {
    return known;
  }

  const texts = Object.keys(modules).map((name) =>
    rendered(() => moduleBodyCached(name, layout)),
  );

  if (key !== undefined) {
    configured.set(key, texts);
  }

  return texts;
};

/**
 * Reads the module SQL the adoption functions below look at, so they can run
 * synchronously. Await it once before `adoptedTables`, `adoptedViews`,
 * `adoptedColumnProblems` or `moduleWritesText`, with the same arguments.
 *
 * @param modules - The configured blocks.
 * @param ownTables - `blocks.<name>.on` tables.
 * @param subjects - The subject layout, when the config has one.
 */
export async function primeAdoption(
  modules: AnyBlocksConfig,
  ownTables?: Readonly<Record<string, string>>,
  subjects?: BlockSqlLayout["subjects"],
): Promise<void> {
  await primeModuleDefaults(Object.keys(modules));

  // The bodies are read only to find their writes.
  if (
    !isMemoized(
      "configured-writes",
      [modules, ownTables, subjects],
      isWriteEntries,
    )
  ) {
    await primeSchemaTexts(configuredTexts(modules, ownTables, subjects));
  }
}

/**
 * Reads the default module SQL that `moduleWritesText` and `adoptedTables` look
 * at for `names`, only where their results are not memoized yet: each module's
 * own render, and the renders of the modules that can write into its tables.
 *
 * @param names - The modules that will be asked about.
 */
export async function primeModuleDefaults(
  names: readonly string[],
): Promise<void> {
  const missing = names.filter(
    (name) =>
      SQL_MODULES[name]?.names !== undefined &&
      !managedText.has(name) &&
      !isMemoized("managed-text", [name], isTextEntries),
  );

  if (missing.length === 0) {
    return;
  }

  const writers = [...new Set(missing.flatMap(defaultWritersOf))].filter(
    (name) => !isMemoized("module-writes", [name], isWriteEntries),
  );

  await primeStatements(writers.map(defaultText));
  await primeSchemaTexts(missing.map(defaultText));

  // Kept now, so a later run that asks about another module renders no writer.
  for (const name of missing) {
    managedTextColumns(name);
  }
}

/** What the default renders write into `module`'s tables, by table. */
function defaultWritesInto(
  module: string,
): ReadonlyMap<string, ReadonlySet<string>> {
  const writes = new Map<string, Set<string>>();

  for (const writer of defaultWritersOf(module)) {
    for (const [table, columns] of moduleWrites(writer)) {
      const into = writes.get(table) ?? new Set<string>();

      for (const column of columns) {
        into.add(column);
      }

      writes.set(table, into);
    }
  }

  return writes;
}

function configuredWrites(
  modules: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>> | undefined,
  subjects: BlockSqlLayout["subjects"],
): ReadonlyMap<string, ReadonlySet<string>> {
  return writesOf(
    memoized(
      "configured-writes",
      [modules, ownTables, subjects],
      isWriteEntries,
      () =>
        entriesOf(
          computedWrites(configuredTexts(modules, ownTables, subjects)),
        ),
    ),
  );
}

const managedText = new Map<
  string,
  ReadonlyMap<string, readonly (readonly [string, boolean])[]>
>();

type TextColumns = ReadonlyMap<string, readonly (readonly [string, boolean])[]>;

const isTextEntries = (
  value: unknown,
): value is readonly (readonly [
  string,
  readonly (readonly [string, boolean])[],
])[] =>
  Array.isArray(value) &&
  value.every(
    (entry) =>
      Array.isArray(entry) &&
      typeof entry[0] === "string" &&
      Array.isArray(entry[1]),
  );

function computeManagedText(module: string): TextColumns {
  const definition = SQL_MODULES[module];
  const ctx = moduleContext(module, {});
  const tables = new Map<string, readonly (readonly [string, boolean])[]>();

  if (definition?.names !== undefined) {
    const defaults = defaultWritesInto(module);

    const types = declaredColumnTypes(
      [{ text: rendered(() => definition.sql) }],
      [ctx.schemaName],
    );

    for (const [logical, spec] of Object.entries(definition.names.tables)) {
      // omitUnless and omitWithout map the table to null. It has no name.
      if (!ctx.hasTable(logical)) {
        continue;
      }

      const { schema, name } = ctx.tableName(logical);
      const declared = types.get(`${schema}.${name}`);
      const written = defaults.get(`${schema}.${name}`);

      if (declared === undefined) {
        continue;
      }

      tables.set(
        logical,
        Object.entries(spec.columns)
          .filter(
            ([column, physical]) =>
              declared.get(physical) === "text" &&
              spec.typed?.includes(column) !== true,
          )
          .map(([column, physical]) => [
            column,
            written?.has(physical) === true,
          ]),
      );
    }
  }

  return tables;
}

function managedTextColumns(module: string): TextColumns {
  const cached = managedText.get(module);

  if (cached !== undefined) {
    return cached;
  }

  const tables = new Map(
    memoized("managed-text", [module], isTextEntries, () => [
      ...computeManagedText(module),
    ]),
  );

  managedText.set(module, tables);

  return tables;
}

/** Whether `module`'s functions write text into `logical.column` by default. */
export function moduleWritesText(
  module: string,
  logical: string,
  column: string,
): boolean {
  return (
    managedTextColumns(module)
      .get(logical)
      ?.some(([name, byDefault]) => name === column && byDefault) === true
  );
}

/** Per logical table, the columns the module's configuration doesn't use. */
function unusedColumns(
  name: string,
  ctx: BlockSqlContext,
): Readonly<Record<string, readonly string[]>> {
  return Object.fromEntries(
    Object.entries(SQL_MODULES[name]?.names?.tables ?? {}).map(
      ([logical, table]) => [logical, table.app?.unused?.(ctx) ?? []],
    ),
  );
}

/**
 * A module's context, or `undefined` when it refuses the config: rendering
 * reports that, so it has no tables here.
 */
function contextOf(
  name: string,
  layout: BlockSqlLayout & { readonly modules: AnyBlocksConfig },
): BlockSqlContext | undefined {
  try {
    const ctx = moduleContext(name, layout, Object.keys(layout.modules));

    unusedColumns(name, ctx);

    return ctx;
  } catch {
    return undefined;
  }
}

/**
 * Every table of the app's that the modules in `modules` use, because
 * `ownTables` lists it or `blocks.<name>.on` names it, with the columns their
 * SQL names: mapped to `null` and unused optional columns are left out.
 */
export function adoptedTables(
  modules: AnyBlocksConfig,
  ownTables?: Readonly<Record<string, string>>,
  views: Pick<
    BlockSqlLayout,
    | "ownViews"
    | "ownColumns"
    | "subjects"
    | "accessProvider"
    | "blockTenantColumn"
  > = {},
): readonly AdoptedTable[] {
  const tables: AdoptedTable[] = [];

  const layout = {
    modules,
    ...(ownTables === undefined ? {} : { ownTables }),
    ...views,
  };

  const contexts = Object.keys(modules).flatMap((name) => {
    const mode = modules[name]?.mode ?? "managed";

    if (SQL_MODULES[name]?.names?.tables === undefined || mode === "custom") {
      return [];
    }

    const ctx = contextOf(name, layout);

    return ctx !== undefined &&
      (ctx.appOwned.length > 0 ||
        (SQL_MODULES[name].appSubjectTables?.(ctx).length ?? 0) > 0)
      ? [[name, ctx] as const]
      : [];
  });

  const written =
    contexts.length > 0
      ? configuredWrites(modules, ownTables, views.subjects)
      : new Map<string, ReadonlySet<string>>();

  for (const [name, ctx] of contexts) {
    const spec = SQL_MODULES[name]!.names!.tables;

    const unchecked = unusedColumns(name, ctx);

    const text = managedTextColumns(name);

    for (const [logical, table] of Object.entries(spec)) {
      if (!ctx.appOwned.includes(logical)) {
        continue;
      }

      const columns: Record<string, string> = {};

      for (const column of Object.keys(table.columns)) {
        if (!ctx.has(logical, column) || unchecked[logical]?.includes(column)) {
          continue;
        }

        columns[column] = ctx.colName(logical, column);
      }

      const { schema, name: tableName } = ctx.tableName(logical);

      tables.push({
        module: name,
        logical,
        schema,
        table: tableName,
        columns,
        textColumns: (text.get(logical) ?? [])
          .filter(
            ([column, byDefault]) =>
              column in columns &&
              !(
                table.mappable?.includes(column) === true &&
                hasValueEntry(ctx.config.values, logical, column)
              ) &&
              (byDefault ||
                written.get(`${schema}.${tableName}`)?.has(columns[column]!) ===
                  true),
          )
          .map(([column]) => column),
      });
    }

    const subjects = SQL_MODULES[name]?.appSubjectTables?.(ctx) ?? [];

    for (const extra of subjects) {
      const columns: Record<string, string> = {};

      for (const [column, physical] of Object.entries(extra.columns)) {
        if (physical !== null) {
          columns[column] = physical;
        }
      }

      tables.push({
        module: name,
        logical: extra.logical,
        schema: extra.schema,
        table: extra.table,
        columns,
        textColumns: [],
      });
    }
  }

  return tables;
}

/**
 * The columns the modules write on the app's other tables (`appSubjectTables`,
 * such as a tag link table) that those tables lack, and the enum columns they
 * write as text. `upgrade` refuses those configs. A column missing from a
 * block's own logical table isn't one: the block adds it.
 */
export async function adoptedColumnProblems(
  modules: AnyBlocksConfig,
  files: readonly { readonly text: string }[],
  schemas: readonly string[],
  ownTables?: Readonly<Record<string, string>>,
  subjects?: BlockSqlLayout["subjects"],
  accessProvider?: BlockSqlLayout["accessProvider"],
): Promise<readonly string[]> {
  await primeAdoption(modules, ownTables, subjects);
  await primeSchemaTexts(files.map((file) => file.text));

  const declared = declaredTableColumns(files, schemas);

  const context = {
    ...(subjects === undefined ? {} : { subjects }),
    ...(accessProvider === undefined ? {} : { accessProvider }),
  };

  const problems = adoptedTables(modules, ownTables, context).flatMap(
    (table) => {
      const columns = declared.get(`${table.schema}.${table.table}`);

      if (
        columns === undefined ||
        SQL_MODULES[table.module]?.names?.tables[table.logical] !== undefined
      ) {
        return [];
      }

      return Object.entries(table.columns)
        .filter(([, physical]) => !columns.has(physical))
        .map(
          ([column, physical]) =>
            `blocks.${table.module} uses ${table.schema}.${table.table}.${physical} (${table.logical}.${column}), but that column is not in the table. Set blocks.${table.module}.on so that column matches the table, or add the column.`,
        );
    },
  );

  return [
    ...problems,
    ...enumColumnProblems(modules, files, schemas, ownTables, context),
  ];
}

function enumColumnProblems(
  modules: AnyBlocksConfig,
  files: readonly { readonly text: string }[],
  schemas: readonly string[],
  ownTables: Readonly<Record<string, string>> | undefined,
  context: Pick<BlockSqlLayout, "subjects" | "accessProvider">,
): readonly string[] {
  const enums = declaredEnums(files);

  if (enums.size === 0) {
    return [];
  }

  const types = declaredColumnTypes(files, schemas);

  return adoptedTables(modules, ownTables, context).flatMap((table) => {
    const declared = types.get(`${table.schema}.${table.table}`);

    if (declared === undefined) {
      return [];
    }

    return table.textColumns.flatMap((logical) => {
      const column = table.columns[logical];
      const type = column === undefined ? undefined : declared.get(column);

      if (
        column === undefined ||
        type === undefined ||
        type.endsWith("]") ||
        !enums.has(qualified(type))
      ) {
        return [];
      }

      return [enumColumnProblem(table, logical, column, qualified(type))];
    });
  });
}

function enumColumnProblem(
  table: AdoptedTable,
  logical: string,
  column: string,
  type: string,
): string {
  return `blocks.${table.module} writes text into ${table.schema}.${table.table}.${column} (${table.logical}.${logical}), which is the enum ${type}. Postgres does not cast text to an enum, so the module's functions fail. Change the column to text with a check constraint on its values.`;
}

/** A block table mapped to a view of the app's. */
export interface AdoptedView {
  readonly module: string;
  readonly logical: string;
  /** `schema.view`. */
  readonly view: string;
  /** Whether Postgres writes through the view to its table. */
  readonly updatable: boolean;
  /** Whether the block's TypeScript API writes rows of the table. */
  readonly writes: boolean;
}

/** The block tables in `modules` that run over the app's views. */
export function adoptedViews(
  modules: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>>,
  views: Required<Pick<BlockSqlLayout, "ownViews">> &
    Pick<BlockSqlLayout, "ownColumns">,
): readonly AdoptedView[] {
  const layout = { modules, ownTables, ...views };

  return Object.keys(modules).flatMap((name): AdoptedView[] => {
    const spec = SQL_MODULES[name]?.names?.tables;
    const ctx = spec === undefined ? undefined : contextOf(name, layout);

    if (spec === undefined || ctx === undefined) {
      return [];
    }

    return ctx.appViews.map((logical) => {
      const { schema, name: table } = ctx.tableName(logical);
      const view = `${schema}.${table}`;

      return {
        module: name,
        logical,
        view,
        updatable: views.ownViews[view]?.updatable === true,
        writes: spec[logical]?.app?.writes !== false,
      };
    });
  });
}
