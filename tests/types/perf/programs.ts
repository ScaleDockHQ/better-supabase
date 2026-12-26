import type {
  CatalogColumn,
  CatalogForeignKey,
  CatalogFunction,
  CatalogTable,
  CatalogUnique,
  Snapshot,
} from "better-supabase/cli";

import { fromCatalog } from "better-supabase/cli";

/** Generators for the programs and snapshots the bench measures. */

export interface Profile {
  readonly tables: number;
  readonly queried: number;
  /**
   * A large app's shape: uuid keys, `unique (id, organization_id)` on every
   * table, composite foreign keys that repeat `organization_id`, and the
   * `graphql_public` schema next to `public`, plus one each of an enum column,
   * a CHECK union, two foreign keys to one table, a view, a JSON override and a
   * function the consumer calls.
   */
  readonly composite: boolean;
}

export const name = (i: number): string => `t${String(i).padStart(3, "0")}`;

export function column(
  columnName: string,
  udt: string,
  options: { nullable?: boolean; default?: string; enum?: boolean } = {},
): CatalogColumn {
  return {
    name: columnName,
    udt,
    format: udt,
    typeSchema: options.enum ? "public" : "pg_catalog",
    isArray: false,
    isEnum: options.enum ?? false,
    nullable: options.nullable ?? false,
    hasDefault: options.default !== undefined,
    default: options.default ?? null,
    identity: null,
    generated: false,
    updatable: true,
    comment: null,
  };
}

export function foreignKey(
  table: string,
  cols: readonly string[],
  ref: string,
  refCols: readonly string[] = ["id"],
): CatalogForeignKey {
  return {
    name: `${table}_${cols.join("_")}_fkey`,
    columns: cols,
    refSchema: "public",
    refTable: ref,
    refColumns: refCols,
    oneToOne: false,
    onDelete: "cascade",
    onUpdate: "no action",
  };
}

export function table(
  tableName: string,
  columns: CatalogColumn[],
  foreignKeys: CatalogForeignKey[],
  uniques: CatalogUnique[] = [],
  options: { view?: boolean; checks?: CatalogTable["checks"] } = {},
): CatalogTable {
  return {
    id: 0,
    schema: "public",
    name: tableName,
    kind: options.view ? "view" : "table",
    rls: !options.view,
    forceRls: false,
    replicaIdentity: options.view ? null : "DEFAULT",
    insertable: !options.view,
    updatable: !options.view,
    comment: null,
    columns,
    primaryKey: options.view ? [] : ["id"],
    uniques,
    foreignKeys,
    checks: options.checks ?? [],
    indexes: [],
    policies: [],
    triggers: [],
    grants: [],
  };
}

/** The function `graphql_public` holds on every Supabase project. */
const GRAPHQL: CatalogFunction = {
  schema: "graphql_public",
  name: "graphql",
  signature:
    '"operationName" text, query text, variables jsonb, extensions jsonb',
  args: ["operationName", "query", "variables", "extensions"].map(
    (arg, index) => ({
      name: arg,
      udt: index < 2 ? "text" : "jsonb",
      isArray: false,
      hasDefault: true,
    }),
  ),
  returnsTable: null,
  returns: "jsonb",
  returnsRelation: null,
  returnsSet: false,
  volatility: "volatile",
  securityDefiner: false,
  language: "sql",
  searchPath: null,
};

const COUNT_ITEMS: CatalogFunction = {
  schema: "public",
  name: "count_items",
  signature: "p_organization_id uuid",
  args: [
    {
      name: "p_organization_id",
      udt: "uuid",
      isArray: false,
      hasDefault: false,
    },
  ],
  returnsTable: null,
  returns: "int4",
  returnsRelation: null,
  returnsSet: false,
  volatility: "stable",
  securityDefiner: false,
  language: "sql",
  searchPath: "",
};

const KIND_CHECK = {
  name: "kind_check",
  definition:
    "CHECK ((kind = ANY (ARRAY['task'::text, 'note'::text, 'call'::text])))",
};

/** `extraColumnOn` names a table that gets one more column, for incremental gen. */
export function snapshot(profile: Profile, extraColumnOn?: string): Snapshot {
  const tables = [
    table(
      "organizations",
      [
        column("id", "uuid", { default: "gen_random_uuid()" }),
        column("name", "text"),
      ],
      [],
    ),
  ];

  for (let i = 0; i < profile.tables - (profile.composite ? 1 : 0); i += 1) {
    const tableName = name(i);

    const columns = [
      column("id", "uuid", { default: "gen_random_uuid()" }),
      column("organization_id", "uuid"),
      column("parent_id", "uuid", { nullable: true }),
      column("name", "text"),
      column("description", "text", { nullable: true }),
      column("amount", "numeric", { nullable: true }),
      column("quantity", "int4", { default: "0" }),
      column("active", "bool", { default: "true" }),
      column("metadata", "jsonb", { nullable: true }),
      column("created_at", "timestamptz", { default: "now()" }),
      column("updated_at", "timestamptz", { default: "now()" }),
      column("archived_at", "timestamptz", { nullable: true }),
    ];

    for (let c = 0; c < 8; c += 1) {
      columns.push(column(`field_${String(c)}`, "text", { nullable: true }));
    }

    if (profile.composite) {
      columns.push(
        column("priority", "priority", { default: "'normal'", enum: true }),
        column("kind", "text", { default: "'task'" }),
      );
    }

    if (tableName === extraColumnOn) {
      columns.push(column("extra", "text", { nullable: true }));
    }

    const keys = [foreignKey(tableName, ["organization_id"], "organizations")];

    if (i > 0) {
      keys.push(
        profile.composite
          ? foreignKey(
              tableName,
              ["parent_id", "organization_id"],
              name(i - 1),
              ["id", "organization_id"],
            )
          : foreignKey(tableName, ["parent_id"], name(i - 1)),
      );
    }

    const uniques = profile.composite
      ? [
          {
            name: `${tableName}_id_organization_id_key`,
            columns: ["id", "organization_id"],
          },
        ]
      : [];

    tables.push(
      table(tableName, columns, keys, uniques, {
        checks: profile.composite ? [KIND_CHECK] : [],
      }),
    );
  }

  if (profile.composite) {
    tables.push(
      table(
        "transfers",
        [
          column("id", "uuid", { default: "gen_random_uuid()" }),
          column("from_organization_id", "uuid"),
          column("to_organization_id", "uuid"),
          column("amount", "numeric"),
        ],
        [
          foreignKey("transfers", ["from_organization_id"], "organizations"),
          foreignKey("transfers", ["to_organization_id"], "organizations"),
        ],
      ),
      table(
        "item_summaries",
        [
          column("id", "uuid", { nullable: true }),
          column("organization_id", "uuid", { nullable: true }),
          column("name", "text", { nullable: true }),
          column("priority", "priority", { nullable: true, enum: true }),
        ],
        [],
        [],
        { view: true },
      ),
    );
  }

  return fromCatalog({
    schemas: profile.composite ? ["public", "graphql_public"] : ["public"],
    tables,
    enums: profile.composite
      ? [
          {
            schema: "public",
            name: "priority",
            values: ["low", "normal", "high"],
          },
        ]
      : [],
    functions: profile.composite ? [GRAPHQL, COUNT_ITEMS] : [],
    buckets: [],
    realtime: [],
  });
}

/**
 * `Database` comes from generated.ts in both modes (mapper mode writes no
 * database.types.ts), so the files and mapper runs check the same program. It
 * is the enriched type: against the plain database.types.ts it costs the
 * composite profile about four times the instantiations (ADR 0638).
 */
export function consumer(profile: Profile): string {
  const lines = [
    "import { createClient, type SupabaseClient } from '@supabase/supabase-js';",
    ...(profile.composite
      ? [`import type { Database } from './generated.ts';`]
      : []),
    "import { createSupabase } from 'better-supabase';",
    "import { membershipsExtension } from 'better-supabase/blocks/memberships';",
    "import { schema } from './generated.ts';",
    "declare const client: SupabaseClient;",
    "const db = createSupabase(schema).use(membershipsExtension()).connect(client);",
    "export async function run(): Promise<void> {",
  ];

  if (profile.composite) {
    lines.push(
      "  const typed = createClient<Database>('https://x.supabase.co', 'key');",
      "  await typed.from('item_summaries').select('id, priority');",
      "  await db.$rpc('count_items', { p_organization_id: 'o' }).orThrow();",
      "  await db.transfers.list({ include: { fromOrganization: { select: ['name'] }, toOrganization: { select: ['name'] } } }).orThrow();",
      "  await db.itemSummaries.list({ where: { priority: 'high' } }).orThrow();",
      `  await db.${name(1)}.update('id', { kind: 'note', priority: 'low', metadata: { tags: ['a'] } }).orThrow();`,
    );
  }

  for (let i = 1; i <= profile.queried; i += 1) {
    const key = name(i);
    const child = name(i + 1);
    lines.push(
      `  await db.${key}.list({ select: ['id', 'name', 'createdAt'], where: { active: true, quantity: { gt: 1 } }, orderBy: { createdAt: 'desc' }, include: { parent: { select: ['id', 'name'] }, ${child}: { select: ['id'] } } }).orThrow();`,
      `  await db.${key}.create({ organizationId: 'o', name: 'n' }, { select: ['id'] }).orThrow();`,
      `  await db.${key}.update('id', { name: 'x' }).orThrow();`,
    );
  }

  lines.push("}", "");

  return lines.join("\n");
}

/**
 * Plain TypeScript with no better-supabase types, so its check time tracks the
 * machine only.
 */
export function calibrationProgram(): string {
  const lines = [
    "type Deep<T> = { readonly [K in keyof T]: T[K] extends object ? Deep<T[K]> : T[K] };",
    "type Pick2<T, K extends keyof T> = { [P in K]: T[P] };",
  ];

  for (let i = 0; i < 400; i += 1) {
    const fields = Array.from(
      { length: 20 },
      (_, f) =>
        `f${String(f)}: ${f % 2 ? "string" : `{ n: number; s: string[] }`};`,
    ).join(" ");

    lines.push(
      `interface I${String(i)} { ${fields} }`,
      `export const v${String(i)}: Pick2<Deep<I${String(i)}>, "f0" | "f1" | "f2"> = { f0: { n: 1, s: [] }, f1: "", f2: { n: 2, s: ["a"] } };`,
    );
  }

  return `${lines.join("\n")}\n`;
}

/** The server program queries this many times the client program's tables. */
const SERVER_QUERY_FACTOR = 3;

/**
 * The server's program: `createServer` over the generated schema, a context per
 * request and reads and writes through `ctx.db`, with the same query shapes as
 * the client program (selection, filters, ordering, two includes) so the
 * context's types are checked against real work. It has its own gate so a
 * change to the server types (ADR 0450) cannot hide in the client program's
 * numbers, and `benchServer` refuses a program that checks below the
 * calibration floor.
 */
export function serverProgram(profile: Profile): string {
  const lines = [
    "import { createSupabase } from 'better-supabase';",
    "import { createServer } from 'better-supabase/server';",
    "import { schema } from './generated.ts';",
    "const server = createServer(createSupabase(schema), { env: { SUPABASE_URL: 'https://x.supabase.co', SUPABASE_PUBLISHABLE_KEY: 'key' } });",
    "export async function run(request: Request): Promise<void> {",
    "  const ctx = await server.context(request);",
    "  const service = server.contextFor(ctx.auth);",
  ];

  if (profile.composite) {
    lines.push(
      "  await ctx.db.$rpc('count_items', { p_organization_id: 'o' }).orThrow();",
      "  await ctx.db.transfers.list({ include: { fromOrganization: { select: ['name'] }, toOrganization: { select: ['name'] } } }).orThrow();",
      "  await ctx.db.itemSummaries.list({ where: { priority: 'high' } }).orThrow();",
    );
  }

  for (let i = 1; i <= profile.queried * SERVER_QUERY_FACTOR; i += 1) {
    const key = name(i);
    const child = name(i + 1);
    lines.push(
      `  await ctx.db.${key}.list({ select: ['id', 'name', 'createdAt'], where: { active: true, quantity: { gt: 1 } }, orderBy: { createdAt: 'desc' }, include: { parent: { select: ['id', 'name'] }, ${child}: { select: ['id'] } } }).orThrow();`,
      `  await ctx.db.${key}.create({ organizationId: 'o', name: 'n' }, { select: ['id'] }).orThrow();`,
      `  await ctx.db.${key}.update('id', { name: 'x' }).orThrow();`,
      `  await service.db.${key}.list({ select: ['id'], where: { active: true } }).orThrow();`,
    );
  }

  lines.push("}", "");

  return lines.join("\n");
}

/**
 * The SQL lane of `better-supabase/database` over the same tables: per queried
 * table a filtered and sorted select, an aggregate over an inner and a left
 * join, a subquery, a `with` query, and an update with returned columns, plus
 * the same lanes in a transaction (ADR 1467).
 */
export function databaseProgram(profile: Profile): string {
  const lines = [
    "import { createSupabase } from 'better-supabase';",
    "import { membershipsExtension } from 'better-supabase/blocks/memberships';",
    "import { and, count, createDatabase, desc, eq, gt, isIn, sum } from 'better-supabase/database';",
    "import type { BetterPostgres } from 'better-supabase/postgres';",
    "import { schema } from './generated.ts';",
    "declare const postgres: BetterPostgres;",
    "const database = createDatabase(createSupabase(schema).use(membershipsExtension()), { postgres });",
    "export async function run(): Promise<void> {",
    "  const db = database.as({ sub: 'u' });",
    "  const { $sql } = db;",
  ];

  for (let i = 1; i <= profile.queried; i += 1) {
    const key = name(i);
    const child = name(i + 1);
    lines.push(
      `  await db.${key}.list({ select: ['id', 'name'], where: { active: true } }).orThrow();`,
      `  const rows${String(i)} = await $sql.from('${key}').select((t) => ({ id: t.${key}.id, name: t.${key}.name })).where((t) => and(eq(t.${key}.active, true), gt(t.${key}.quantity, 1))).orderBy((t) => desc(t.${key}.createdAt)).limit(20).all().orThrow();`,
      `  const first${String(i)}: string | undefined = rows${String(i)}[0]?.name;`,
      `  void first${String(i)};`,
      `  await $sql.from('${key}').innerJoin('organizations', (t) => eq(t.organizations.id, t.${key}.organizationId)).leftJoin('${child}', (t) => eq(t.${child}.parentId, t.${key}.id)).select((t) => ({ organization: t.organizations.name, total: sum(t.${child}.quantity), n: count() })).groupBy((t) => t.organizations.name).having(() => gt(count(), 1)).orderBy((_t, output) => desc(output.total)).all().orThrow();`,
      `  await $sql.with('recent', $sql.from('${child}').select((t) => ({ parentId: t.${child}.parentId, n: count() })).groupBy((t) => t.${child}.parentId)).from('${key}').leftJoin('recent', (t) => eq(t.recent.parentId, t.${key}.id)).select((t) => ({ id: t.${key}.id, n: t.recent.n })).where((t) => isIn(t.${key}.organizationId, $sql.from('organizations').select((o) => ({ id: o.organizations.id })))).all().orThrow();`,
      `  await $sql.update('${key}').set((t) => ({ name: t.${key}.name })).where((t) => eq(t.${key}.id, 'x')).returning((t) => ({ id: t.${key}.id })).all().orThrow();`,
    );
  }

  lines.push(
    `  await db.$transaction(async (tx) => { await tx.${name(1)}.list().orThrow(); return tx.$sql.insert('${name(1)}').values({ organizationId: 'o', name: 'n' }).run(); }).orThrow();`,
    "}",
    "",
  );

  return lines.join("\n");
}

/**
 * A `defineConfig` call typed against a provider with a large key union: 300
 * keys, 40 subjects that name keys, 20 roles that list them and 5 blocks that
 * rename an action. The permission typing is the one change that can grow the
 * config's check time, so it has its own gate (ADR 0323).
 */
export function configProgram(): string {
  const keys = Array.from(
    { length: 300 },
    (_, i) => `"res${String(i % 40)}.act${String(i)}"`,
  );

  const key = (i: number): string => keys.at(i % keys.length) ?? "";

  const roles = Array.from(
    { length: 20 },
    (_, r) =>
      `      r${String(r)}: [${Array.from({ length: 15 }, (_, k) => key(r * 15 + k)).join(", ")}],`,
  );

  const subjects = Array.from(
    { length: 40 },
    (_, i) =>
      `    s${String(i)}: { table: "public.s${String(i)}", permissions: { read: ${key(i)}, write: { key: ${key(i + 40)}, also: ${key(i + 80)} } } },`,
  );

  return `import type { AuthorizationProvider } from "better-supabase/config";

import { defineConfig } from "better-supabase/config";

type Key = ${keys.join(" | ")};

declare const provider: AuthorizationProvider<Key>;

export default defineConfig({
  auth: { authorization: provider },
  blocks: [
    {
      block: "permissions",
      roles: {
${roles.join("\n")}
      },
    },
    { block: "tasks", permissions: { read: ${key(1)} } },
  ],
  recordTypes: {
${subjects.join("\n")}
  },
});
`;
}

/** A wide read set and a three-level include, plus the schema of the wide one. */
export function readSetProgram(): string {
  return `import { createSupabase } from "../../../../../packages/better-supabase/src/core/define.ts";
import {
  defineReadSet,
  type ReadSetResult,
} from "../../../../../packages/better-supabase/src/core/read-set.ts";
import { resultSchema } from "../../../../../packages/better-supabase/src/result-schema/index.ts";
import { schema } from "../../../../../packages/better-supabase/tests/fixtures/generated-camel.ts";

const db = createSupabase(schema);

const wide = defineReadSet(db, "wide", {}, (s) => ({
  customers: s.customers.list(),
  notes: s.notes.list(),
  organizations: s.organizations.list(),
  locations: s.locations.list(),
  memberships: s.memberships.list(),
  contacts: s.contacts.list(),
  tags: s.tags.list(),
  tasks: s.tasks.list(),
}));

const deep = defineReadSet(db, "deep", {}, (s) => ({
  rows: s.customers.list({
    select: ["id", "name"],
    include: {
      locations: {
        include: {
          organization: { include: { memberships: true } },
        },
      },
    },
  }),
}));

type Wide = ReadSetResult<typeof wide>;
type Deep = ReadSetResult<typeof deep>;
type Checked = NonNullable<
  ReturnType<typeof resultSchema<typeof wide>>["~standard"]["types"]
>["output"];

type Equal<A, B> =
  (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2
    ? true
    : false;

const _same: Equal<Checked, Wide> = true;
const _nested: Deep["rows"][number]["locations"][number]["organization"]["memberships"] =
  [];

void _same;
void _nested;
`;
}

/**
 * A `supabase gen types` style `Database` with `tables` tables, the shape
 * supabase-js types `db.$client` with. Every table but the first has a foreign
 * key to the hub table `organizations` and two to earlier tables. No real
 * schema is used.
 */
export function supabaseJsSchema(tables: number): string {
  const names = [
    "organizations",
    ...Array.from(
      { length: tables - 1 },
      (_, i) => `table_${String(i + 1).padStart(3, "0")}`,
    ),
  ];

  const columns = [
    ["id", "string"],
    ["organization_id", "string"],
    ["ref_a_id", "string | null"],
    ["ref_b_id", "string | null"],
    ["name", "string"],
    ["amount", "number"],
    ["active", "boolean"],
    ["note", "string | null"],
    ["metadata", "Json"],
    ["quantity", "number | null"],
    ["created_at", "string"],
    ["updated_at", "string"],
  ] as const;

  const body = names.map((tableName, i) => {
    const references: (readonly [string, string])[] = [];

    if (i > 0) {
      references.push(["organization_id", "organizations"]);
    }

    if (i > 1) {
      references.push(["ref_a_id", names[1 + ((i * 7) % (i - 1))] ?? ""]);
    }

    if (i > 2) {
      references.push(["ref_b_id", names[1 + ((i * 13) % (i - 1))] ?? ""]);
    }

    const rowFields = (optional: (index: number) => boolean): string =>
      columns
        .map(
          ([column, type], index) =>
            `          ${column}${optional(index) ? "?" : ""}: ${type}`,
        )
        .join("\n");

    const relationships = references
      .map(
        ([column, target]) => `          {
            foreignKeyName: "${tableName}_${column}_fkey"
            columns: ["${column}"]
            isOneToOne: false
            referencedRelation: "${target}"
            referencedColumns: ["id"]
          },`,
      )
      .join("\n");

    return `      ${tableName}: {
        Row: {
${rowFields(() => false)}
        }
        Insert: {
${rowFields((index) => index > 0)}
        }
        Update: {
${rowFields(() => true)}
        }
        Relationships: [
${relationships}
        ]
      }`;
  });

  return `export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]

export type Database = {
  __InternalSupabase: { PostgrestVersion: "13" }
  public: {
    Tables: {
${body.join("\n")}
    }
    Views: { [_ in never]: never }
    Functions: { [_ in never]: never }
    Enums: { [_ in never]: never }
    CompositeTypes: { [_ in never]: never }
  }
}
`;
}

/**
 * Supabase-js error paths on `supabaseJsSchema(250)`, next to the same calls
 * spelled right. A mistyped table name (supabase/supabase-js#2964) and an
 * unknown embed on the hub table (supabase/supabase-js#2965) cost postgrest-js
 * far more than the query they meant; `db.$client` inherits both.
 */
export const SUPABASE_JS_PATHS = {
  table: { query: `from("table_100").select("id")`, errors: false },
  mistypedTable: { query: `from("table_10O").select("id")`, errors: true },
  embed: {
    query: `from("organizations").select("id, table_100(id)")`,
    errors: false,
  },
  unknownEmbed: {
    query: `from("organizations").select("id, table_1OO(id)")`,
    errors: false,
  },
} as const;

export function supabaseJsProgram(query: string): string {
  return `import { createClient } from "@supabase/supabase-js";
import type { Database } from "./db.ts";

const supabase = createClient<Database>("http://localhost", "key");

export const read = () => supabase.${query};
`;
}
