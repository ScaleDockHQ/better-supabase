import { beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { blockFileState } from "../../src/sql/markers.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { ownTablesOf } from "../fixtures/own-tables.ts";

// Refactors of the module builders keep every file here byte-identical; an
// intended change to the SQL goes in its own commit with the golden diff.

export const NAMES: readonly string[] = Object.keys(SQL_MODULES);

interface Variant {
  readonly name: string;
  readonly applies: (module: string) => boolean;
  readonly modules: (module: string) => readonly string[];
  readonly layout: (module: string) => BlockSqlLayout;
  /** `modules` and `layout` ignore the module, so one render serves them all. */
  readonly shared?: true;
}

const VARIANTS: readonly Variant[] = [
  {
    name: "alone",
    applies: () => true,
    modules: (module) => [module],
    layout: () => ({}),
  },
  {
    name: "with every module",
    applies: (module) => module !== "pgtap",
    modules: () => NAMES.filter((name) => name !== "pgtap"),
    layout: () => ({ modules: { usage: { options: { history: true } } } }),
    shared: true,
  },
  {
    name: "schema app_private",
    applies: () => true,
    modules: (module) => [module],
    layout: (module) => ({ modules: { [module]: { schema: "app_private" } } }),
  },
  {
    name: "api schema",
    applies: () => true,
    modules: (module) => [module],
    layout: (module) => ({ modules: { [module]: { api: "api" } } }),
  },
  {
    name: "over the app's tables",
    applies: (module) =>
      Object.values(SQL_MODULES[module]?.names?.tables ?? {}).some(
        (table) => table.app !== undefined,
      ),
    modules: (module) => [module],
    layout: (module) => {
      const modules = { [module]: { ...OVER_APP_OPTIONS[module] } };

      return { modules, ownTables: ownTablesOf(modules, [module]) };
    },
  },
  {
    name: "tenant column renamed",
    applies: (module) =>
      !KEEPS_TENANT.has(module) &&
      Object.keys(tenantColumns(module)).length > 0,
    modules: (module) => [module],
    layout: () => ({
      modules: Object.fromEntries(
        NAMES.filter((name) => !KEEPS_TENANT.has(name)).map((name) => [
          name,
          { columns: tenantColumns(name) },
        ]),
      ),
    }),
  },
  {
    name: "searched subject",
    applies: (module) => module === "search",
    modules: () => ["search"],
    layout: () => ({
      subjects: {
        customer: {
          table: "public.customers",
          idType: "uuid",
          title: "name",
          search: {
            title: "label",
            from: { view: "public.customer_search", key: "customer_id" },
            columns: ["name"],
            watch: [
              {
                table: "public.orders",
                key: "id",
                via: "customer_id",
                columns: ["title"],
              },
            ],
          },
        },
      },
    }),
  },
];

const TENANT_RENAMED: Variant = VARIANTS.find(
  (each) => each.name === "tenant column renamed",
)!;

/** Modules that refuse a renamed column on a table they create or keep in Vault. */
const KEEPS_TENANT: ReadonlySet<string> = new Set([
  "credentials",
  "webhook-inbox",
  "incoming-webhooks",
]);

/**
 * `columns` renaming the tenant column of each of the module's tables to
 * `org_id`.
 */
function tenantColumns(module: string): Record<string, { tenant: string }> {
  return Object.fromEntries(
    Object.entries(SQL_MODULES[module]?.names?.tables ?? {})
      .filter(([, table]) => "tenant" in table.columns)
      .map(([name]) => [name, { tenant: "org_id" }]),
  );
}

/** Options a module refuses to render over the app's tables without. */
const OVER_APP_OPTIONS: Record<string, { options: Record<string, unknown> }> = {
  webhooks: { options: { defaultFormat: "standard" } },
};

type Rendered = ReturnType<typeof renderBlocks> | { readonly error: unknown };

const RENDERS = new Map<string, Rendered>();

function filesOf(variant: Variant, module: string): Rendered {
  const key = variant.shared ? variant.name : `${variant.name}\u0000${module}`;

  let rendered = RENDERS.get(key);

  if (rendered === undefined) {
    try {
      rendered = renderBlocks(variant.modules(module), variant.layout(module));
    } catch (error) {
      rendered = { error };
    }

    RENDERS.set(key, rendered);
  }

  return rendered;
}

const EVERY_MODULE = NAMES.filter((name) => name !== "pgtap");

let everyModule: ReturnType<typeof renderBlocks> | undefined;

function renderEveryModule(): ReturnType<typeof renderBlocks> {
  everyModule ??= renderBlocks(EVERY_MODULE, {});

  return everyModule;
}

function render(variant: Variant, module: string): string {
  const files = filesOf(variant, module);

  if ("error" in files) {
    const cause = files.error;

    return `-- ==== ${variant.name}: throws\n-- ${String(cause instanceof Error ? cause.message : cause)}\n`;
  }

  return files
    .filter((file) => file.module === module)
    .map(
      (file) =>
        `-- ==== ${variant.name}: ${file.kind} ${file.path}\n${file.contents}`,
    )
    .join("\n");
}

export function registerGoldenSnapshots(names: readonly string[]): void {
  describe("SQL module output", () => {
    // The shared variants render every module at once. Rendered here, no
    // module test pays for them, so adding a module moves no cost onto the
    // first test of a half (oauth-server took 26 s on a CI shard).
    beforeAll(() => {
      for (const variant of VARIANTS.filter((each) => each.shared)) {
        filesOf(variant, "");
      }
    }, 180_000);

    // A module renders once per variant: up to 15 s in the unit time budget,
    // and past the 20 s default on a loaded CI shard (tasks in run 48764787332).
    it.each(names)(
      "%s renders the golden SQL",
      { timeout: 60_000 },
      async (module) => {
        const out = VARIANTS.filter((variant) => variant.applies(module))
          .map((variant) => render(variant, module))
          .join("\n");

        await expect(out).toMatchFileSnapshot(`__golden__/${module}.sql`);
      },
    );

    // Here and not in one test over every module: that rendered each module in
    // every variant again, past 180 s with coverage on a CI runner, while these
    // shards have the renders cached already.
    it.each(names)(
      "%s stamps every file with the hash of its own body",
      (module) => {
        const unstamped = VARIANTS.filter((variant) =>
          variant.applies(module),
        ).flatMap((variant) => {
          const files = filesOf(variant, module);

          return "error" in files
            ? []
            : files
                .filter((file) => !stampChecked(file.contents))
                .map((file) => `${variant.name}: ${file.path}`);
        });

        expect(unstamped).toEqual([]);
      },
    );

    // Per module in these shards, on their cached renders: over every module
    // in one test it took past the 20 s default on a loaded CI shard (run
    // 48764787332).
    it.each(names.filter((module) => TENANT_RENAMED.applies(module)))(
      "%s names no tenant_id column once every tenant column is renamed",
      (module) => {
        const files = filesOf(TENANT_RENAMED, module);

        const left =
          "error" in files
            ? [`${module}: ${String(files.error)}`]
            : files
                .filter((file) => file.module === module)
                .flatMap((file) =>
                  file.contents
                    .split("\n")
                    .map((line) =>
                      line.replace(COMMENT, "").replaceAll(LITERAL, "''"),
                    )
                    .filter((line) => TENANT_ID.test(line))
                    .map((line) => line.trim()),
                );

        expect(left).toEqual([]);
      },
    );
  });
}

const CLEAN_BODIES = new Set<string>();

/** Whether `body` carries the hash of its own text, checking each body once. */
function stampChecked(body: string): boolean {
  if (CLEAN_BODIES.has(body)) {
    return true;
  }

  const clean = blockFileState(body) === "clean";

  if (clean) {
    CLEAN_BODIES.add(body);
  }

  return clean;
}

export function registerGoldenChecks(): void {
  describe("SQL module output", () => {
    // Rendering every module twice takes about 2 s locally and 20 to 21 s on
    // a loaded CI runner, past the 20 s default.
    it(
      "renders the same files whatever order the modules come in",
      { timeout: 60_000 },
      () => {
        const forward = renderEveryModule();

        const reversed = new Map(
          renderBlocks(EVERY_MODULE.toReversed(), {}).map((file) => [
            file.path,
            file.contents,
          ]),
        );

        expect(
          forward
            .filter((file) => reversed.get(file.path) !== file.contents)
            .map((file) => file.path),
        ).toEqual([]);
      },
    );

    it("stamps every file of the render with every module", () => {
      expect(
        renderEveryModule()
          .filter((file) => blockFileState(file.contents) !== "clean")
          .map((file) => file.path),
      ).toEqual([]);
    });

    it("gives every table one owning module", () => {
      const owners = new Map<string, Set<string>>();

      for (const file of renderEveryModule()) {
        for (const match of file.contents.matchAll(CREATE_TABLE)) {
          const table = (match[1] ?? "").replaceAll('"', "");
          const modules = owners.get(table) ?? new Set<string>();
          modules.add(file.module);
          owners.set(table, modules);
        }
      }

      const shared = [...owners]
        .filter(([table, modules]) => modules.size > 1 && table !== REGISTRY)
        .map(([table, modules]) => `${table}: ${[...modules].join(", ")}`);

      expect(shared).toEqual([]);
    });
  });
}

const COMMENT = /--.*$/u;
const LITERAL = /'(?:[^']|'')*'/gu;
const TENANT_ID = /\btenant_id\b/u;

const CREATE_TABLE = /create table (?:if not exists )?("?\w+"?\."?\w+"?)/giu;

/** The modules registry every module writes its row to. */
const REGISTRY = "better_supabase.blocks";
