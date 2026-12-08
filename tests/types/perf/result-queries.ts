/**
 * The synthetic schemas and repository calls of the result type measurement
 * (`result-types.ts`, ADR 1315) and of the `results` entry of `bench.ts`.
 */
import type {
  CatalogColumn,
  CatalogTable,
  Snapshot,
} from "better-supabase/cli";

import { fromCatalog } from "better-supabase/cli";

import { column, foreignKey, name, table } from "./programs.ts";

/** Calls per kind program; each call uses another table, as apps do. */
export const CALLS = 24;

/** Column counts of the wide tables of a schema with `tables` tables. */
function wideTables(tables: number): readonly number[] {
  if (tables >= 500) {
    return [100, 200, 400, 400, 400, 400];
  }

  return tables >= 150 ? [100, 200, 400, 400] : [100, 400];
}

export type Mode = "payload" | "explicit";

// ---------------------------------------------------------------------------
// Schema

export interface ColumnSpec {
  readonly name: string;
  readonly ts: string;
}

const camel = (value: string): string =>
  value.replaceAll(/_([a-z0-9])/g, (_, c: string) => c.toUpperCase());

/** The base columns of every table, with their generated TypeScript type. */
const BASE: readonly (readonly [CatalogColumn, string])[] = [
  [column("id", "uuid", { default: "gen_random_uuid()" }), "string"],
  [column("organization_id", "uuid"), "string"],
  [column("parent_id", "uuid", { nullable: true }), "string | null"],
  [column("name", "text"), "string"],
  [column("description", "text", { nullable: true }), "string | null"],
  [column("quantity", "int4", { default: "0" }), "number"],
  [column("active", "bool", { default: "true" }), "boolean"],
  [column("created_at", "timestamptz", { default: "now()" }), "string"],
  [column("updated_at", "timestamptz", { default: "now()" }), "string"],
  ...Array.from(
    { length: 12 },
    (_, c) =>
      [
        column(`field_${String(c)}`, "text", { nullable: true }),
        "string | null",
      ] as const,
  ),
];

const wideName = (i: number): string => `w${String(i).padStart(2, "0")}`;

export interface Schema {
  readonly tables: number;
  readonly wide: readonly number[];
  /** Columns per table key (camel case), for the hand-written types. */
  readonly columns: ReadonlyMap<string, readonly ColumnSpec[]>;
}

/** A generated schema: what the hand-written types need, and the snapshot. */
export interface GeneratedSchema {
  readonly schema: Schema;
  readonly catalog: Snapshot;
}

export function buildSchema(tables: number): GeneratedSchema {
  const wide = wideTables(tables);
  const columns = new Map<string, ColumnSpec[]>();

  const catalogTables: CatalogTable[] = [
    table(
      "organizations",
      [
        column("id", "uuid", { default: "gen_random_uuid()" }),
        column("name", "text"),
      ],
      [],
    ),
  ];

  columns.set("organizations", [
    { name: "id", ts: "string" },
    { name: "name", ts: "string" },
  ]);

  // A chain: every table's `parent_id` points at the table before it, and
  // every table belongs to an organization, as tenant tables do.
  for (let i = 0; i < tables - 1 - wide.length; i += 1) {
    const tableName = name(i);
    const keys = [foreignKey(tableName, ["organization_id"], "organizations")];

    if (i > 0) {
      keys.push(foreignKey(tableName, ["parent_id"], name(i - 1)));
    }

    catalogTables.push(
      table(
        tableName,
        BASE.map(([c]) => c),
        keys,
      ),
    );
    columns.set(
      tableName,
      BASE.map(([c, ts]) => ({ name: camel(c.name), ts })),
    );
  }

  for (const [w, width] of wide.entries()) {
    const tableName = wideName(w);

    const extra = Array.from({ length: width - BASE.length }, (_, c) =>
      c % 3 === 0
        ? ([
            column(`c${String(c)}`, "int4", { nullable: true }),
            "number | null",
          ] as const)
        : ([
            column(`c${String(c)}`, "text", { nullable: true }),
            "string | null",
          ] as const),
    );

    const all = [...BASE, ...extra];
    catalogTables.push(
      table(
        tableName,
        all.map(([c]) => c),
        [
          foreignKey(tableName, ["organization_id"], "organizations"),
          foreignKey(tableName, ["parent_id"], name(0)),
        ],
      ),
    );
    columns.set(
      tableName,
      all.map(([c, ts]) => ({ name: camel(c.name), ts })),
    );
  }

  return {
    schema: { tables, wide, columns },
    catalog: fromCatalog({
      schemas: ["public"],
      tables: catalogTables,
      enums: [],
      functions: [],
      buckets: [],
      realtime: [],
    }),
  };
}

// ---------------------------------------------------------------------------
// Query kinds

/** One read: its table, selected columns and included relations. */
export interface Read {
  readonly table: string;
  /** `null` reads every column. */
  readonly select: readonly string[] | null;
  readonly include: readonly Relation[];
}

export interface Relation {
  readonly key: string;
  readonly many: boolean;
  readonly nullable: boolean;
  /** `true` includes every column with no options. */
  readonly read: Read;
  readonly bare: boolean;
}

const parentOf = (i: number, read: Read): Relation => ({
  key: "parent",
  many: false,
  nullable: true,
  read: { ...read, table: name(i - 1) },
  bare: false,
});

const childrenOf = (i: number, read: Read): Relation => ({
  key: name(i + 1),
  many: true,
  nullable: false,
  read: { ...read, table: name(i + 1) },
  bare: false,
});

function argsOf(read: Read): string {
  const parts: string[] = [];

  if (read.select) {
    parts.push(`select: [${read.select.map((c) => `"${c}"`).join(", ")}]`);
  }

  if (read.include.length > 0) {
    parts.push(
      `include: { ${read.include
        .map((r) => `${r.key}: ${r.bare ? "true" : argsOf(r.read)}`)
        .join(", ")} }`,
    );
  }

  return `{ ${parts.join(", ")} }`;
}

function typeOf(schema: Schema, read: Read): string {
  const columns = schema.columns.get(read.table) ?? [];

  const picked = read.select
    ? columns.filter((c) => read.select?.includes(c.name))
    : columns;

  const fields = picked.map((c) => `${c.name}: ${c.ts}`);

  for (const relation of read.include) {
    const inner = typeOf(schema, relation.read);
    fields.push(
      `${relation.key}: ${
        relation.many
          ? `(${inner})[]`
          : relation.nullable
            ? `${inner} | null`
            : inner
      }`,
    );
  }

  return `{ ${fields.join("; ")} }`;
}

/** Reads every selected field and one field of each relation. */
function accessOf(read: Read, path: string): string[] {
  const fields = read.select ?? ["id", "name"];
  const out = fields.map((f) => `${path}.${f}`);

  for (const relation of read.include) {
    const next = relation.many
      ? `${path}.${relation.key}[0]!`
      : relation.nullable
        ? `${path}.${relation.key}!`
        : `${path}.${relation.key}`;

    out.push(...accessOf(relation.read, next));
  }

  return out;
}

export interface Call {
  readonly read: Read;
  readonly method: "list" | "get" | "page" | "create";
}

export type QueryKind =
  | "getRow"
  | "listSelect"
  | "listInclude"
  | "pageInclude"
  | "nested3"
  | "createSelect"
  | "wideRow"
  | "wideSelect50"
  | "wideSelectAll"
  | `deep${string}`
  | `fanOut${string}`;

const sel = ["id", "name", "createdAt"] as const;

function deepRead(top: number, depth: number): Read {
  const read: Read = { table: name(top), select: ["id"], include: [] };

  if (depth === 0) {
    return read;
  }

  return { ...read, include: [parentOf(top, deepRead(top - 1, depth - 1))] };
}

/** The calls of one kind program. */
export function callsOf(
  schema: Schema,
  kind: QueryKind,
  count: number = CALLS,
): Call[] {
  const plain = (make: (i: number) => Call): Call[] =>
    Array.from({ length: count }, (_, k) => make(k + 2));

  if (kind.startsWith("deep")) {
    const depth = Number(kind.slice("deep".length));

    // Four chains that end on different tables.
    return Array.from({ length: 4 }, (_, k) => ({
      method: "list",
      read: deepRead(depth + 1 + k, depth),
    }));
  }

  if (kind.startsWith("fanOut")) {
    const width = Number(kind.slice("fanOut".length));

    return [
      {
        method: "list",
        read: {
          table: "organizations",
          select: ["id"],
          include: Array.from({ length: width }, (_, k) => ({
            key: name(k),
            many: true,
            nullable: false,
            read: { table: name(k), select: ["id"], include: [] },
            bare: false,
          })),
        },
      },
    ];
  }

  const wideColumns = (w: number): string[] =>
    (schema.columns.get(wideName(w)) ?? []).map((c) => c.name);

  switch (kind) {
    case "getRow": {
      return plain((i) => ({
        method: "get",
        read: { table: name(i), select: null, include: [] },
      }));
    }

    case "listSelect": {
      return plain((i) => ({
        method: "list",
        read: { table: name(i), select: sel, include: [] },
      }));
    }

    case "listInclude": {
      return plain((i) => ({
        method: "list",
        read: {
          table: name(i),
          select: sel,
          include: [
            parentOf(i, { table: "", select: ["id", "name"], include: [] }),
            childrenOf(i, { table: "", select: ["id"], include: [] }),
          ],
        },
      }));
    }

    case "pageInclude": {
      return plain((i) => ({
        method: "page",
        read: {
          table: name(i),
          select: sel,
          include: [
            parentOf(i, { table: "", select: ["id", "name"], include: [] }),
          ],
        },
      }));
    }

    case "nested3": {
      return plain((i) => ({ method: "list", read: deepRead(i + 3, 3) }));
    }

    case "createSelect": {
      return plain((i) => ({
        method: "create",
        read: { table: name(i), select: ["id", "name"], include: [] },
      }));
    }

    case "wideRow": {
      return schema.wide.map((_, w) => ({
        method: "list",
        read: { table: wideName(w), select: null, include: [] },
      }));
    }

    case "wideSelect50": {
      return schema.wide.map((_, w) => ({
        method: "list",
        read: {
          table: wideName(w),
          select: wideColumns(w).slice(w, w + 50),
          include: [],
        },
      }));
    }

    case "wideSelectAll": {
      return schema.wide.map((_, w) => ({
        method: "list",
        read: { table: wideName(w), select: wideColumns(w), include: [] },
      }));
    }

    default: {
      throw new Error(`unknown kind ${kind}`);
    }
  }
}

export const QUERY_KINDS: readonly QueryKind[] = [
  "getRow",
  "listSelect",
  "listInclude",
  "pageInclude",
  "nested3",
  "createSelect",
  "wideRow",
  "wideSelect50",
  "wideSelectAll",
  "deep8",
  "deep16",
  "fanOut32",
  "fanOut64",
];

/** The mixed file: the six common kinds over 24 tables each. */
export const MIXED: readonly QueryKind[] = [
  "getRow",
  "listSelect",
  "listInclude",
  "pageInclude",
  "nested3",
  "createSelect",
];

export function program(
  schema: Schema,
  calls: readonly Call[],
  mode: Mode,
): string {
  const lines = [
    "import type { SupabaseClient } from '@supabase/supabase-js';",
    "import { createSupabase } from 'better-supabase';",
    "import { schema } from './generated.ts';",
    "declare const client: SupabaseClient;",
    "declare function use(...values: unknown[]): void;",
    "const db = createSupabase(schema).connect(client);",
  ];

  for (const [index, call] of calls.entries()) {
    if (mode === "explicit") {
      lines.push(`interface R${String(index)} ${typeOf(schema, call.read)}`);
    }
  }

  lines.push("export async function run(): Promise<void> {");

  for (const [index, call] of calls.entries()) {
    const args = argsOf(call.read);

    const withReturns =
      mode === "explicit"
        ? args.replace(
            /^\{ /,
            `{ returns: null as unknown as R${String(index)}, `,
          )
        : args;

    const repo = `db.${call.read.table}`;
    const variable = `r${String(index)}`;

    switch (call.method) {
      case "get": {
        lines.push(
          `  const ${variable} = await ${repo}.get("id", ${withReturns}).orThrow();`,
          `  use(${accessOf(call.read, variable).join(", ")});`,
        );
        break;
      }

      case "list": {
        lines.push(
          `  const ${variable} = await ${repo}.list(${withReturns}).orThrow();`,
          `  use(${accessOf(call.read, `${variable}[0]!`).join(", ")});`,
        );
        break;
      }

      case "create": {
        lines.push(
          `  const ${variable} = await ${repo}.create({ organizationId: "o", name: "n" }, ${withReturns}).orThrow();`,
          `  use(${accessOf(call.read, variable).join(", ")});`,
        );
        break;
      }

      case "page": {
        lines.push(
          `  const ${variable} = await ${repo}.page(${withReturns.replace(/^\{ /, "{ size: 20, withCount: true, ")}).orThrow();`,
          `  use(${variable}.page.total, ${accessOf(call.read, `${variable}.items[0]!`).join(", ")});`,
        );
        break;
      }

      default: {
        const unreachable: never = call.method;

        throw new Error(`unknown method ${String(unreachable)}`);
      }
    }
  }

  lines.push("}", "");

  return lines.join("\n");
}

/**
 * Checks that each hand-written type is the type `Payload` computes, so the
 * explicit mode measures the same results.
 */
export function equalityProgram(
  schema: Schema,
  calls: readonly Call[],
): string {
  const lines = [
    "import type { SupabaseClient } from '@supabase/supabase-js';",
    "import { createSupabase } from 'better-supabase';",
    "import { schema } from './generated.ts';",
    "declare const client: SupabaseClient;",
    "const db = createSupabase(schema).connect(client);",
    "type Equal<A, B> = (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2 ? true : false;",
    "type Plain<T> = { [K in keyof T]: T[K] extends readonly (infer E)[] ? Plain<E>[] : T[K] extends object | null ? Plain<NonNullable<T[K]>> | Extract<T[K], null> : T[K] };",
    "export async function run(): Promise<void> {",
  ];

  for (const [index, call] of calls.entries()) {
    if (call.method === "page") {
      continue;
    }

    const args = argsOf(call.read);

    const invocation =
      call.method === "get"
        ? `get("id", ${args})`
        : call.method === "create"
          ? `create({ organizationId: "o", name: "n" }, ${args})`
          : `list(${args})`;

    const read = `db.${call.read.table}.${invocation}.orThrow()`;
    const one = call.method === "list" ? "[number]" : "";
    lines.push(
      `  const e${String(index)} = await ${read};`,
      `  const _e${String(index)}: Equal<Plain<(typeof e${String(index)})${one}>, Plain<${typeOf(schema, call.read)}>> = true; void _e${String(index)};`,
    );
  }

  lines.push("}", "");

  return lines.join("\n");
}

/** The `better-supabase.config.json` both scripts generate the schemas with. */
export const RESULTS_CONFIG = {
  database: { source: { snapshot: "snapshot.json" } },
  gen: {
    casing: "camel",
    file: "generated.ts",
    tableModules: false,
    blockModules: false,
    tasks: ["types"],
  },
} as const;

/** The schema size of the `results` gate in `bench.ts`. */
export const RESULTS_TABLES = 150;

/**
 * The `results` gate's program: the six common kinds over 24 tables each, a
 * select of every column of the 400 column tables, a 16 level include, a 24
 * level include (the deepest that checks, ADR 1315) and 64 embeds in one read.
 */
export function resultsProgram(schema: Schema): string {
  return program(
    schema,
    [
      ...MIXED.flatMap((kind) => callsOf(schema, kind)),
      ...callsOf(schema, "wideSelectAll"),
      ...callsOf(schema, "deep16"),
      ...callsOf(schema, "deep24").slice(0, 1),
      ...callsOf(schema, "fanOut64"),
    ],
    "payload",
  );
}
