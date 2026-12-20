import { describe, expect, it } from "vitest";

import type { Lint } from "../../../src/cli/doctor/advisors.ts";
import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type {
  Catalog,
  CatalogColumn,
  CatalogTable,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const base = await parseSnapshot(fixture);

type Mutable<T> = { -readonly [K in keyof T]: T[K] };

function snapshot(change: (tables: Mutable<CatalogTable>[]) => void): Snapshot {
  const copy = structuredClone(toCatalog(base)) as Mutable<Catalog>;
  change(copy.tables as Mutable<CatalogTable>[]);

  return fromCatalog(copy);
}

const table = (tables: Mutable<CatalogTable>[], name: string) =>
  tables.find((entry) => entry.name === name)!;

const context = (
  snap: Snapshot,
  extra: Partial<DoctorContext> = {},
): DoctorContext => ({
  config: resolveConfig(
    { auth: { tenant: { column: "organization_id" } } },
    "/project",
  ),
  snapshot: snap,
  configToml: undefined,
  envFiles: [],
  gitignore: "",
  sources: [],
  ...extra,
});

const run = (ctx: DoctorContext, code: string) =>
  runRules(
    ctx,
    RULES.filter((rule) => rule.code === code),
  );

const tier = (
  type: string | undefined,
): NonNullable<DoctorContext["symbols"]> => ({
  root: "/app",
  tier: {
    version: "7.1.0",
    references: () => [],
    declaration: () => undefined,
    typeOf: () => type,
    failure: () => undefined,
    close: () => {},
  },
});

const column = (overrides: Partial<CatalogColumn>): CatalogColumn => ({
  name: "meta",
  udt: "jsonb",
  format: "jsonb",
  typeSchema: "pg_catalog",
  isArray: false,
  isEnum: false,
  nullable: true,
  hasDefault: false,
  default: null,
  identity: null,
  generated: false,
  updatable: true,
  comment: null,
  ...overrides,
});

describe("schema design rules", () => {
  it("pass the fixture schema", async () => {
    for (const code of [
      "BS216",
      "BS217",
      "BS218",
      "BS219",
      "BS220",
      "BS221",
      "BS226",
      "BS227",
    ]) {
      expect(await run(context(base), code)).toEqual([]);
    }
  });

  it("flags foreign keys without an index and defers to splinter's lint (BS216)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.indexes = notes.indexes.filter(
        (index) => index.columns[0] !== "customer_id",
      );
    });

    expect(await run(context(snap), "BS216")).toMatchObject([
      {
        target: "public.notes.notes_customer_id_fkey",
        message: expect.stringContaining(
          "create index on public.notes (customer_id, organization_id);",
        ),
      },
    ]);

    const lint = {
      name: "unindexed_foreign_keys",
      title: "Unindexed foreign keys",
      level: "INFO",
      facing: "EXTERNAL",
      categories: ["PERFORMANCE"],
      description: "",
      detail: "notes has an unindexed foreign key",
      remediation: "",
      metadata: {
        schema: "public",
        name: "notes",
        type: "table",
        fkey_name: "notes_customer_id_fkey",
      },
      cache_key: "unindexed_foreign_keys_public_notes_notes_customer_id_fkey",
    } satisfies Lint;

    const advisors = { describe: "test", lints: () => Promise.resolve([lint]) };

    const both = await runRules(
      context(snap, { advisors }),
      RULES.filter((rule) => ["BS200", "BS216"].includes(rule.code)),
    );

    expect(both.map((finding) => finding.code)).toEqual(["BS200"]);
    expect(
      (await run(context(snap, { advisors }), "BS216")).map(
        (finding) => finding.target,
      ),
    ).toEqual(["public.notes.notes_customer_id_fkey"]);
  });

  it("corrects splinter's unindexed_foreign_keys and unused_index lints (BS200, BS216)", async () => {
    const lintOf = (overrides: Partial<Lint>): Lint => ({
      name: "unindexed_foreign_keys",
      title: "Unindexed foreign keys",
      level: "INFO",
      facing: "EXTERNAL",
      categories: ["PERFORMANCE"],
      description: "",
      detail: "detail",
      remediation: "",
      metadata: {
        schema: "public",
        name: "notes",
        type: "table",
        fkey_name: "notes_customer_id_fkey",
      },
      cache_key: "unindexed_foreign_keys_public_notes_notes_customer_id_fkey",
      ...overrides,
    });

    const withIndex = (index: {
      name: string;
      columns: string[];
      partial?: boolean;
      predicate?: string;
    }) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        notes.indexes = [
          ...notes.indexes.filter(
            (entry) => entry.columns[0] !== "customer_id",
          ),
          { unique: false, primary: false, partial: false, ...index },
        ];
      });

    const findings = async (snap: Snapshot, lints: Lint[], codes: string[]) =>
      (
        await runRules(
          context(snap, {
            advisors: { describe: "test", lints: () => Promise.resolve(lints) },
          }),
          RULES.filter((rule) => codes.includes(rule.code)),
        )
      ).map((finding) => `${finding.code} ${finding.target ?? ""}`);

    // Failing: the key's columns in another order are a cover, so splinter's
    // finding is dropped.
    const reordered = withIndex({
      name: "notes_org_customer",
      columns: ["organization_id", "customer_id"],
    });

    expect(await findings(reordered, [lintOf({})], ["BS200"])).toEqual([]);

    // Passing through: no cover at all, so splinter's finding stays and BS216
    // does not repeat it.
    const bare = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.indexes = notes.indexes.filter(
        (index) => index.columns[0] !== "customer_id",
      );
    });

    expect(await findings(bare, [lintOf({})], ["BS200", "BS216"])).toEqual([
      "BS200 public.notes",
    ]);

    // A partial index on another predicate is no cover: splinter at the pinned
    // commit says nothing, so BS216 reports the key.
    const softDeleted = withIndex({
      name: "notes_live_customer",
      columns: ["customer_id", "organization_id"],
      partial: true,
      predicate: "(archived_at IS NULL)",
    });

    expect(await findings(softDeleted, [], ["BS200", "BS216"])).toEqual([
      "BS216 public.notes.notes_customer_id_fkey",
    ]);

    // unused_index: the only cover of a foreign key is kept out, another
    // unused index stays.
    const sole = withIndex({
      name: "notes_customer_idx",
      columns: ["customer_id", "organization_id"],
    });

    const unused = (index: string) =>
      lintOf({
        name: "unused_index",
        title: "Unused Index",
        metadata: { schema: "public", name: "notes", type: "table" },
        cache_key: `unused_index_public_notes_${index}`,
      });

    expect(
      await findings(
        sole,
        [unused("notes_customer_idx"), unused("notes_title_idx")],
        ["BS200"],
      ),
    ).toEqual(["BS200 public.notes"]);

    // Behind an exclusion constraint, known from the database.
    const database = {
      describe: "test",
      session: true,
      query: <R>(sql: string) =>
        Promise.resolve(
          (sql.includes("contype = 'x'")
            ? [{ schema: "public", name: "notes_title_idx" }]
            : []) as R[],
        ),
    };

    expect(
      (
        await runRules(
          context(sole, {
            database,
            advisors: {
              describe: "test",
              lints: () => Promise.resolve([unused("notes_title_idx")]),
            },
          }),
          RULES.filter((rule) => rule.code === "BS200"),
        )
      ).map((finding) => finding.code),
    ).toEqual([]);
  });

  it("accepts partial indexes that only skip null keys (BS216)", async () => {
    const partial = (predicate: string | undefined) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        notes.indexes = [
          ...notes.indexes.filter(
            (index) => index.columns[0] !== "customer_id",
          ),
          {
            name: "notes_customer_partial",
            columns: ["customer_id", "organization_id"],
            unique: false,
            primary: false,
            partial: true,
            ...(predicate === undefined ? {} : { predicate }),
          },
        ];
      });

    for (const predicate of [
      "(customer_id IS NOT NULL)",
      "((customer_id IS NOT NULL) AND (organization_id IS NOT NULL))",
      '("customer_id" is not null)',
    ]) {
      expect(await run(context(partial(predicate)), "BS216")).toEqual([]);
    }

    for (const predicate of [
      "(archived_at IS NULL)",
      "((customer_id IS NOT NULL) AND (archived_at IS NULL))",
      undefined,
    ]) {
      expect(
        (await run(context(partial(predicate)), "BS216")).map(
          (finding) => finding.target,
        ),
      ).toEqual(["public.notes.notes_customer_id_fkey"]);
    }
  });

  it("flags tenant foreign keys without the tenant column (BS217)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.foreignKeys = notes.foreignKeys.map((key) =>
        key.refTable === "customers"
          ? { ...key, columns: ["customer_id"], refColumns: ["id"] }
          : key,
      );
    });

    expect(await run(context(snap), "BS217")).toMatchObject([
      {
        target: "public.notes.notes_customer_id_fkey",
        message: expect.stringContaining(
          "reference `(customer_id, organization_id)`",
        ),
      },
    ]);
  });

  it("accepts a same-tenant trigger for BS217 and recommends the composite key as info (BS217)", async () => {
    const guarded = (unique: boolean) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        notes.foreignKeys = notes.foreignKeys.map((key) =>
          key.refTable === "customers"
            ? { ...key, columns: ["customer_id"], refColumns: ["id"] }
            : key,
        );
        notes.triggers = [
          {
            name: "bsb_same_tenant_customer_id",
            timing: "before",
            events: ["insert", "update"],
            level: "row",
            function: "better_supabase.same_tenant",
          },
        ];

        const customers = table(tables, "customers");

        customers.indexes = customers.indexes.filter((index) => !index.unique);
        customers.uniques = unique
          ? [{ name: "customers_id_org", columns: ["id", "organization_id"] }]
          : [];
      });

    expect(await run(context(guarded(false)), "BS217")).toEqual([]);
    expect(await run(context(guarded(true)), "BS217")).toMatchObject([
      {
        severity: "info",
        message: expect.stringContaining("composite foreign key"),
      },
    ]);
  });

  it("accepts a marked app trigger that compares the tenant column (BS217)", async () => {
    const snap = (uniqueIndex: boolean) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        notes.foreignKeys = notes.foreignKeys.map((key) =>
          key.refTable === "customers"
            ? { ...key, columns: ["customer_id"], refColumns: ["id"] }
            : key,
        );

        const customers = table(tables, "customers");

        customers.uniques = [];
        customers.indexes = [
          ...customers.indexes.filter((index) => !index.unique),
          ...(uniqueIndex
            ? [
                {
                  ...customers.indexes[0]!,
                  name: "customers_id_org",
                  unique: true,
                  columns: ["organization_id", "id"],
                },
              ]
            : []),
        ];
      });

    const trigger = (compare: string) => ({
      path: "supabase/schemas/notes.sql",
      text: `create function public.check_customer() returns trigger language plpgsql as $$
-- @bsb same-tenant-guard column=customer_id
begin
  if (select ${compare} from public.customers c where c.id = new.customer_id) then
    raise exception 'other tenant';
  end if;
  return new;
end
$$;
create trigger notes_customer before insert or update on public.notes for each row execute function public.check_customer();`,
    });

    const migration = {
      ...trigger("c.organization_id <> new.organization_id"),
      path: "supabase/migrations/1_notes.sql",
    };

    expect(
      await run(
        context(snap(false), {
          sqlFiles: [trigger("c.organization_id <> new.organization_id")],
        }),
        "BS217",
      ),
    ).toEqual([]);
    expect(
      await run(
        context(snap(true), {
          sqlFiles: [trigger("c.organization_id <> new.organization_id")],
        }),
        "BS217",
      ),
    ).toMatchObject([
      {
        severity: "info",
        message: expect.stringContaining("unique (id, organization_id)"),
      },
    ]);
    expect(
      await run(
        context(snap(false), { sqlFiles: [trigger("false")] }),
        "BS217",
      ),
    ).toMatchObject([{ severity: "warning" }]);
    expect(
      await run(context(snap(false), { sqlFiles: [migration] }), "BS217"),
    ).toMatchObject([{ severity: "warning" }]);
  });

  it("flags soft-delete tables without a partial index (BS218)", async () => {
    const snap = snapshot((tables) => {
      const customers = table(tables, "customers");
      customers.indexes = customers.indexes.filter((index) => !index.partial);
    });

    expect(await run(context(snap), "BS218")).toMatchObject([
      { target: "public.customers.archived_at" },
    ]);

    const other = snapshot((tables) => {
      const customers = table(tables, "customers");
      customers.indexes = customers.indexes.map((index) =>
        index.partial ? { ...index, predicate: "(status = 'x'::text)" } : index,
      );
    });

    expect(await run(context(other), "BS218")).toHaveLength(1);
  });

  it("flags containment filters on columns without GIN (BS219)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [...notes.columns, column({})];
    });

    const sources = [
      { path: "src/notes.ts", text: 'q.contains("meta", { pinned: true })' },
    ];

    expect(await run(context(snap, { sources }), "BS219")).toMatchObject([
      {
        target: "public.notes.meta",
        message: expect.stringContaining("using gin (meta jsonb_path_ops)"),
      },
    ]);
    expect(await run(context(snap), "BS219")).toEqual([]);

    const indexed = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [...notes.columns, column({})];
      notes.indexes = [
        ...notes.indexes,
        {
          name: "notes_meta_idx",
          columns: ["meta"],
          unique: false,
          primary: false,
          partial: false,
          method: "gin",
          predicate: null,
        },
      ];
    });

    expect(await run(context(indexed, { sources }), "BS219")).toEqual([]);
  });

  it("attributes a function's containment filter to the tables it names (BS219)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [...notes.columns, column({})];
    });

    const withFunctions = (...definitions: string[]): Snapshot => ({
      ...snap,
      generator: {
        ...snap.generator,
        functions: [
          ...snap.generator.functions,
          ...definitions.map((definition, at) => ({
            ...snap.generator.functions[0]!,
            schema: "public",
            name: `fn_${String(at)}`,
            definition,
          })),
        ],
      },
    });

    expect(
      await run(
        context(
          withFunctions(
            "select 1 from public.notes n where n.id = $1",
            "select 1 from public.other o where o.meta ? 'pinned'",
          ),
        ),
        "BS219",
      ),
    ).toEqual([]);
    expect(
      await run(
        context(
          withFunctions(
            "select 1 from public.notes n where n.meta @> '{}'::jsonb",
          ),
        ),
        "BS219",
      ),
    ).toMatchObject([{ target: "public.notes.meta" }]);
    expect(
      await run(
        context(
          withFunctions(
            "select 1 from public.notes n where not (n.meta ? 'pinned')",
            "select case when n.meta ? 'pinned' then 1 else 0 end from public.notes n",
          ),
        ),
        "BS219",
      ),
    ).toEqual([]);
    expect(
      await run(
        context(
          withFunctions(
            "begin case v_kind when 'a' then perform 1 from public.notes n where n.meta ? 'pinned'; else null; end case; end",
          ),
        ),
        "BS219",
      ),
    ).toMatchObject([{ target: "public.notes.meta" }]);
  });

  it("flags column types to avoid (BS220)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [
        ...notes.columns,
        column({ name: "sent", udt: "timestamp", format: "timestamp" }),
        column({ name: "raw", udt: "json", format: "json" }),
      ];
    });

    expect(await run(context(snap), "BS220")).toMatchObject([
      {
        message:
          "public.notes: sent is timestamp, use timestamptz; raw is json, use jsonb.",
      },
    ]);
  });

  it("flags direct connections in serverless apps (BS221)", async () => {
    const envFiles = [
      {
        path: ".env.local",
        text: "# DATABASE_URL=postgres://postgres:x@db.abcdefgh.supabase.co:5432/postgres\nDATABASE_URL=postgres://postgres:x@db.abcdefgh.supabase.co:5432/postgres\nPOOLED_URL=postgres://postgres.abc:x@aws-0-eu-central-1.pooler.supabase.com:6543/postgres\n",
      },
    ];

    const sources = [
      { path: "app/api/route.ts", text: "export async function GET() {}" },
    ];

    const findings = await run(context(base, { envFiles, sources }), "BS221");

    expect(findings).toMatchObject([
      {
        target: ".env.local:DATABASE_URL",
        location: { file: ".env.local", line: 2 },
      },
    ]);
    expect(findings[0]!.message).not.toContain("postgres:x@");
    expect(await run(context(base, { envFiles }), "BS221")).toEqual([]);
  });

  it("flags prepared statements through the transaction pooler (BS226)", async () => {
    const pooled = {
      path: ".env.local",
      text: "# DIRECT=postgres://postgres:x@db.abcdefgh.supabase.co:5432/postgres\nDATABASE_URL=postgres://postgres.abc:x@aws-0-eu-central-1.pooler.supabase.com:6543/postgres\nPRISMA_URL=postgres://postgres.abc:x@aws-0-eu-central-1.pooler.supabase.com:6543/postgres?pgbouncer=true\n",
    };

    const sources = [
      {
        path: "src/db.ts",
        text: 'import postgres from "postgres";\n\nexport const sql = postgres(process.env.DATABASE_URL!);\n',
      },
      {
        path: "src/db-safe.ts",
        text: 'import postgres from "postgres";\n\nexport const sql = postgres(url, { prepare: false });\n',
      },
      {
        path: "src/prisma.ts",
        text: 'import { PrismaClient } from "@prisma/client";\n\nexport const prisma = new PrismaClient();\n',
      },
    ];

    const findings = await run(
      context(base, { envFiles: [pooled], sources }),
      "BS226",
    );

    expect(findings).toMatchObject([
      {
        severity: "warning",
        target: "src/db.ts:postgres",
        location: { file: "src/db.ts", line: 1 },
      },
      {
        target: ".env.local:DATABASE_URL",
        location: { file: ".env.local", line: 2 },
      },
    ]);
    expect(findings[1]!.message).not.toContain("postgres.abc:x@");

    expect(
      await run(
        context(base, {
          envFiles: [{ path: ".env.local", text: pooled.text.split("\n")[0]! }],
          sources,
        }),
        "BS226",
      ),
    ).toEqual([]);
    expect(
      await run(
        context(base, { envFiles: [pooled], sources: [sources[1]!] }),
        "BS226",
      ),
    ).toEqual([]);
  });

  it("reads the pooler URL from a value or a string, not a comment (BS226)", async () => {
    const url =
      "postgres://postgres.abc:x@aws-0-eu-central-1.pooler.supabase.com:6543/postgres";

    const commented = {
      path: "src/db.ts",
      text: `import postgres from "postgres";\n// const old = "${url}";\n/* "${url}" */\nexport const sql = postgres(process.env.DATABASE_URL!);\n`,
    };

    expect(
      await run(context(base, { envFiles: [], sources: [commented] }), "BS226"),
    ).toEqual([]);

    const inString = {
      path: "src/db.ts",
      text: `import postgres from "postgres";\nexport const sql = postgres(\`${url}\`);\n`,
    };

    expect(
      await run(context(base, { envFiles: [], sources: [inString] }), "BS226"),
    ).toHaveLength(1);

    const quoted = { path: ".env", text: `export DATABASE_URL="${url}"\n` };

    expect(
      await run(
        context(base, {
          envFiles: [quoted],
          sources: [
            {
              path: "src/prisma.ts",
              text: 'import { PrismaClient } from "@prisma/client";\n',
            },
          ],
        }),
        "BS226",
      ),
    ).toMatchObject([{ target: ".env:DATABASE_URL", location: { line: 1 } }]);
  });

  it("reports app table columns that drifted from appTables (BS228)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [
        ...notes.columns,
        column({ name: "meta" }),
        column({
          name: "rating",
          udt: "int4",
          format: "int4",
          nullable: false,
        }),
      ];
    });

    const withTables = (
      columns: Record<
        string,
        { type: "jsonb" | "text" | "integer"; nullable?: boolean }
      >,
    ): DoctorContext =>
      context(snap, {
        config: resolveConfig(
          {
            auth: { tenant: { column: "organization_id" } },
            appTables: { notes: { columns } },
          },
          "/project",
        ),
      });

    expect(
      await run(
        withTables({
          meta: { type: "jsonb" },
          rating: { type: "integer", nullable: false },
          later: { type: "text" },
        }),
        "BS228",
      ),
    ).toEqual([]);

    expect(
      await run(
        withTables({
          meta: { type: "text", nullable: false },
          rating: { type: "integer" },
        }),
        "BS228",
      ),
    ).toMatchObject([
      {
        severity: "warning",
        target: "public.notes.meta",
        message: expect.stringContaining(
          "is jsonb in the database and text in appTables, and is nullable in the database and required in appTables",
        ),
      },
      {
        target: "public.notes.rating",
        message: expect.stringContaining(
          "is not null in the database and nullable in appTables",
        ),
      },
    ]);
  });

  it("expects text for an encrypted app table column (BS228)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [
        ...notes.columns,
        column({ name: "born", udt: "text", format: "text" }),
        column({ name: "plain", udt: "date", format: "date" }),
      ];
    });

    const withBorn = (encrypted: boolean): DoctorContext =>
      context(snap, {
        config: resolveConfig(
          {
            auth: { tenant: { column: "organization_id" } },
            appTables: {
              notes: { columns: { born: { type: "date", encrypted } } },
            },
          },
          "/project",
        ),
      });

    expect(await run(withBorn(true), "BS228")).toEqual([]);
    expect(await run(withBorn(false), "BS228")).toMatchObject([
      {
        target: "public.notes.born",
        message: expect.stringContaining(
          "is text in the database and date in appTables",
        ),
      },
    ]);

    const encryptedPlain = context(snap, {
      config: resolveConfig(
        {
          auth: { tenant: { column: "organization_id" } },
          appTables: {
            notes: { columns: { plain: { type: "date", encrypted: true } } },
          },
        },
        "/project",
      ),
    });

    expect(await run(encryptedPlain, "BS228")).toMatchObject([
      {
        target: "public.notes.plain",
        message: expect.stringContaining(
          "is date in the database and encrypted text in appTables",
        ),
      },
    ]);
  });

  it("reports offset pagination and exact counts (BS227)", async () => {
    const sources = [
      {
        path: "src/lists.ts",
        text: [
          "export const customers = defineList({",
          '  pagination: "offset",',
          "});",
          "// pagination: 'offset' was the old default",
          "const { count } = await supabase",
          '  .from("notes")',
          "  .select(\"*\", { count: 'exact' });",
          'export const notes = defineList({ pagination: "cursor", count: "planned" });',
        ].join("\n"),
      },
    ];

    expect(await run(context(base, { sources }), "BS227")).toMatchObject([
      {
        severity: "info",
        target: "src/lists.ts:2:pagination",
        location: { file: "src/lists.ts", line: 2 },
        message: expect.stringContaining('Use `pagination: "cursor"`'),
      },
      {
        target: "src/lists.ts:7:count",
        location: { file: "src/lists.ts", line: 7 },
        message: expect.stringContaining('`count: "planned"`'),
      },
    ]);
  });

  it("ignores scale and pooler signs in comments and strings (BS221, BS226, BS227)", async () => {
    const sources = [
      {
        path: "src/quiet.ts",
        text: [
          "/* export const runtime = 'edge'; Deno.serve(handler); */",
          "const doc = \"pagination: 'offset', count: 'exact', db.count()\";",
          "// import postgres from 'postgres'",
          "// const p = new PrismaClient()",
          "export const ok = 1;",
        ].join("\n"),
      },
    ];

    for (const code of ["BS221", "BS226", "BS227"]) {
      expect(await run(context(base, { sources }), code)).toEqual([]);
    }
  });

  it("drops containment and count calls on a receiver TypeScript types as a collection (BS219, BS227)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [...notes.columns, column({})];
    });

    const sources = [
      {
        path: "src/notes.ts",
        text: 'q.contains("meta", { pinned: true });\nconst n = await seen.count();\n',
      },
    ];

    for (const type of ["Set<string>", undefined, "Db<Database>"]) {
      const symbols = tier(type);
      const dropped = type === "Set<string>";

      expect(
        (await run(context(snap, { sources, symbols }), "BS219")).length > 0,
      ).toBe(!dropped);
      expect(
        (await run(context(base, { sources, symbols }), "BS227")).length > 0,
      ).toBe(!dropped);
    }
  });

  it("reports count() without a mode (BS227)", async () => {
    const sources = [
      {
        path: "src/counts.ts",
        text: [
          "const a = await db.customers.count();",
          "const b = await db.customers.count({ where: { open: true } });",
          'const c = await db.customers.count({ mode: "planned" });',
          'const d = await db.customers.count({ where: { open: true }, mode: "estimated" });',
        ].join("\n"),
      },
    ];

    const findings = await run(context(base, { sources }), "BS227");

    expect(findings.map((finding) => finding.target)).toEqual([
      "src/counts.ts:1:count-mode",
      "src/counts.ts:2:count-mode",
    ]);
  });

  it("flags int8 sequences and numeric columns decoded as number (BS222)", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.columns = [
        ...notes.columns,
        column({
          name: "seq",
          udt: "int8",
          format: "int8",
          identity: "always",
        }),
        column({
          name: "counter",
          udt: "int8",
          format: "int8",
          default: "nextval('notes_counter_seq'::regclass)",
        }),
        column({ name: "views", udt: "int8", format: "int8" }),
        column({ name: "amount", udt: "numeric", format: "numeric" }),
      ];
    });

    const asNumber = context(snap, {
      config: resolveConfig(
        {
          auth: { tenant: { column: "organization_id" } },
          gen: { codecs: { int8: "number", numeric: "number" } },
        },
        "/project",
      ),
    });

    expect(await run(asNumber, "BS222")).toMatchObject([
      {
        target: "public.notes",
        message:
          'public.notes id (int8), seq (int8), counter (int8), amount (numeric) decode as number and lose precision past 2^53. Set `int8: "bigint"` and `numeric: "string"` in `codecs`.',
      },
      { target: "public.notifications" },
    ]);

    expect(await run(context(snap), "BS222")).toEqual([]);
  });

  it("flags exposed functions returning an int8 or numeric scalar (BS223)", async () => {
    const template = base.generator.functions[0]!;

    const fn = (
      name: string,
      returnType: string,
      extra: Partial<typeof template> = {},
    ) => ({
      ...template,
      name,
      schema: "public",
      return_type: returnType,
      identity_argument_types: "",
      is_set_returning_function: false,
      ...extra,
    });

    const snap: Snapshot = {
      ...base,
      generator: {
        ...base.generator,
        functions: [
          fn("total_cents", "bigint"),
          fn("scores", "numeric", { is_set_returning_function: true }),
          fn("ids", "bigint[]", { identity_argument_types: "p uuid" }),
          fn("label", "text"),
          fn("rows", "record"),
          fn("hidden_total", "bigint", { schema: "private" }),
        ],
      },
    };

    expect(await run(context(snap), "BS223")).toMatchObject([
      {
        target: "public.total_cents",
        severity: "info",
        message: expect.stringContaining(
          "public.total_cents() returns bigint, which PostgREST sends as a JSON number",
        ),
      },
      {
        target: "public.scores",
        message: expect.stringContaining("returns setof numeric"),
      },
      {
        target: "public.ids",
        message: expect.stringContaining(
          "public.ids(p uuid) returns bigint[], which PostgREST sends as a JSON number and `$rpc` can't cast. Return it as text (`returns text[]`",
        ),
      },
    ]);
  });

  it("ignores an unclosed count and a comment, and reports two foreign keys (BS630)", async () => {
    const sources = [
      {
        path: "src/open.ts",
        text: ["// db.count()", "const open = db.notes.count("].join("\n"),
      },
    ];

    expect(await run(context(base, { sources }), "BS227")).toEqual([]);

    const key = (
      name: string,
      column: string,
    ): CatalogTable["foreignKeys"][number] => ({
      name,
      columns: [column],
      refSchema: "public",
      refTable: "users",
      refColumns: ["id"],
      oneToOne: false,
      onDelete: "no action",
      onUpdate: "no action",
    });

    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");

      notes.foreignKeys = [
        key("notes_author_fkey", "author_id"),
        key("notes_owner_fkey", "owner_id"),
        key("notes_same_fkey", "author_id"),
      ];
    });

    const findings = await run(context(snap), "BS630");

    expect(findings.map((finding) => finding.target)).toContain("public.notes");

    const same = snapshot((tables) => {
      table(tables, "notes").foreignKeys = [
        key("notes_author_fkey", "author_id"),
        key("notes_author_pair_fkey", "author_id"),
      ];
    });

    expect(await run(context(same), "BS630")).toEqual([]);
  });
});
