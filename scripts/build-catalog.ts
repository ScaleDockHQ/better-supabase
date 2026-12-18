/**
 * Writes the blocks catalog the marketing site renders (`/blocks`) from
 * `SQL_MODULES`, so the pages never drift from the registry. The marketing
 * `build`, `dev`, `typecheck`, `lint` and `test` tasks depend on it. It also
 * writes the preset catalog (`src/preset/catalog.generated.ts`), which
 * `better-supabase/preset` resolves against without importing the SQL
 * renderers, the block hint codes and messages
 * (`src/blocks/hint-codes.generated.ts`,
 * `src/blocks/messages/hint-messages.generated.ts`) and the adoptable-tables
 * table on the own-schemas docs page. All are committed, and `pnpm
 * catalog:check` (`--check`, part of `pnpm verify`) fails when one is stale.
 */
import {
  existsSync,
  globSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { dirname, join } from "node:path";
import { argv, exit } from "node:process";
import * as v from "valibot";

// A relative import, not `better-supabase/sql`: Vercel installs only the
// marketing app's dependencies, so the root has no link to the package.
import type {
  AnyBlock,
  BlockCategory,
} from "../packages/better-supabase/src/blocks/define-block.ts";
import type { EntitySurface } from "../packages/better-supabase/src/blocks/entity-surface.ts";
import type { PortName } from "../packages/better-supabase/src/blocks/ports.ts";
import type {
  PresetCatalog,
  PresetCatalogBlock,
  PresetCatalogEntitySchemas,
  PresetCatalogEntityType,
  PresetCatalogManifest,
  PresetGlueItem,
} from "../packages/better-supabase/src/preset/catalog-types.ts";
import type { PresetAccess } from "../packages/better-supabase/src/preset/fields.ts";
import type { BlockSql } from "../packages/better-supabase/src/sql/index.ts";

import { ENTITY_SCHEMA_KINDS } from "../packages/better-supabase/src/blocks/entity-schema.ts";
import { withSearchDefault } from "../packages/better-supabase/src/blocks/entity-search.ts";
import { PORT_NAMES } from "../packages/better-supabase/src/blocks/ports.ts";
import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";
import {
  entityNames,
  entityNoun,
} from "../packages/better-supabase/src/core/entity-naming.ts";
import { isRecord } from "../packages/better-supabase/src/core/guards.ts";
import { PRESET_TENANT_NAMES } from "../packages/better-supabase/src/preset/fields.ts";
import {
  namedPreset,
  PRESET_GROUPS,
  PRESET_NAMES,
  PRESETS,
} from "../packages/better-supabase/src/preset/presets.ts";
import { resolvePreset } from "../packages/better-supabase/src/preset/resolve.ts";
import { tenantNameClashes } from "../packages/better-supabase/src/sql/entity-clashes.ts";
import {
  renderBlocks,
  SQL_MODULES,
} from "../packages/better-supabase/src/sql/index.ts";
import {
  isOperationModule,
  moduleOperations,
} from "../packages/better-supabase/src/sql/modules/permissions-model.ts";
import { formatNameRegistry } from "../packages/better-supabase/src/sql/name-sets.ts";
import {
  adoptableTablesCurrent,
  OWN_SCHEMAS_PAGE,
  withAdoptableTables,
} from "./adoptable-tables.ts";
import {
  blockHintMessages,
  blockHints,
  formatBlockHintMessages,
  formatBlockHints,
} from "./block-hints.ts";
import {
  AUTOMATIONS_PAGE,
  MATRIX_PAGE,
  moduleMatrix,
  defaultAutomations,
  withDefaultAutomations,
  withModuleMatrix,
} from "./composition-docs.ts";
import {
  ENTITY_MATRIX_PAGE,
  entityMatrix,
  withEntityMatrix,
} from "./entity-matrix.ts";

/**
 * The blocks a block works with: what it integrates and the generic blocks it
 * contributes to.
 */
function worksWith(module: {
  readonly integrates?: readonly string[];
  readonly contributes?: object;
}): readonly string[] {
  return [
    ...new Set([
      ...(module.integrates ?? []),
      ...Object.keys(module.contributes ?? {}),
    ]),
  ];
}

const ROOT = join(import.meta.dirname, "..");
const PACKAGE_JSON = join(ROOT, "packages/better-supabase/package.json");
const EXPORTS_JSON = join(ROOT, "packages/better-supabase/api/exports.json");
const DOCS_BLOCKS = join(ROOT, "apps/docs/content/docs/(blocks)/blocks");

export const CATALOG_FILE: string = join(
  ROOT,
  "apps/marketing/lib/catalog.json",
);

export const PRESET_CATALOG_FILE: string = join(
  ROOT,
  "packages/better-supabase/src/preset/catalog.generated.ts",
);

export const BLOCK_CATALOG_FILE: string = join(
  ROOT,
  "packages/better-supabase/src/preset/block-catalog.generated.ts",
);

export const NAME_REGISTRY_FILE: string = join(
  ROOT,
  "packages/better-supabase/src/blocks/name-registry.generated.ts",
);

const BLOCKS_SRC = join(ROOT, "packages/better-supabase/src/blocks");

export const HINT_CODES_FILE: string = join(
  BLOCKS_SRC,
  "hint-codes.generated.ts",
);

export const HINT_MESSAGES_FILE: string = join(
  BLOCKS_SRC,
  "messages",
  "hint-messages.generated.ts",
);

export const CATEGORIES = [
  "Identity & access",
  "Tenancy & accounts",
  "Collaboration",
  "Notifications & messaging",
  "Growth & engagement",
  "CRM & sales",
  "Work management",
  "People",
  "Billing & commerce",
  "Scheduling",
  "Content & files",
  "AI",
  "Automation",
  "Developer platform",
  "Admin & compliance",
  "Database primitives",
] as const;

export type Category = (typeof CATEGORIES)[number];

/** The catalog heading for each manifest category. */
const CATEGORY_TITLES = {
  identity: "Identity & access",
  tenancy: "Tenancy & accounts",
  collaboration: "Collaboration",
  messaging: "Notifications & messaging",
  growth: "Growth & engagement",
  crm: "CRM & sales",
  work: "Work management",
  people: "People",
  commerce: "Billing & commerce",
  scheduling: "Scheduling",
  content: "Content & files",
  ai: "AI",
  automation: "Automation",
  developer: "Developer platform",
  admin: "Admin & compliance",
  database: "Database primitives",
} as const satisfies Readonly<Record<BlockCategory, Category>>;

export interface CatalogBlock {
  readonly name: string;
  readonly title: string;
  readonly category: Category;
  readonly description: string;
  readonly requires: readonly string[];
  readonly integrates: readonly string[];
  readonly modes: readonly string[];
  /** Outbox event types the module emits when the outbox is installed. */
  readonly events: readonly string[];
  /**
   * The `better-supabase/blocks/<name>` subpath, when the block has a
   * TypeScript side.
   */
  readonly subpath: string | null;
  /**
   * The registry item with the block's React hooks
   * (`@better-supabase/use-<name>`) and its source file, when there is one.
   */
  readonly react: { readonly item: string; readonly source: string } | null;
  /** The docs page that covers the module. */
  readonly docs: string;
  /** Derived table-mapping support from `names.tables[*].app` (D3). */
  readonly mapping: {
    readonly level: "full" | "partial" | "none";
    readonly tables: readonly string[];
  };
}

/** A named preset, for the home page's switcher and gallery. */
export interface CatalogPreset {
  readonly name: string;
  readonly title: string;
  readonly description: string;
  readonly group: string;
  readonly groupTitle: string;
  /** Every block it installs, in install order, with the ones it requires. */
  readonly blocks: readonly string[];
}

export interface Catalog {
  readonly categories: readonly Category[];
  readonly blocks: readonly CatalogBlock[];
  readonly presets: readonly CatalogPreset[];
}

/** The category of the block whose manifest installs the module. */
export function categoryOf(name: string): Category {
  const block = BLOCK_MANIFESTS.find((each) => each.sql.includes(name));

  if (block === undefined) {
    throw new Error(
      `build-catalog: no block manifest installs the "${name}" module; add it to one's \`sql\`.`,
    );
  }

  return CATEGORY_TITLES[block.category];
}

/**
 * The description of the block named like `module`: the manifest's, since the
 * manifest is the source of truth, or the module's own for a module another
 * block installs (a block's `sql` can list several modules).
 */
function descriptionOf(module: { name: string; description: string }): string {
  const manifest = BLOCK_MANIFESTS.find((each) => each.name === module.name);

  return manifest === undefined || manifest.description === ""
    ? module.description
    : manifest.description;
}

/** Module name to docs page, from the Blocks table in `blocks/index.mdx`. */
function docsPages(): ReadonlyMap<string, string> {
  const index = readFileSync(join(DOCS_BLOCKS, "index.mdx"), "utf-8");
  const pages = new Map<string, string>();

  for (const line of index.split("\n")) {
    const row = /^\| \[[^\]]+\]\((\/docs\/[^)]+)\)\s*\|[^|]*\|([^|]*)\|/.exec(
      line,
    );

    if (!row?.[1] || row[2] === undefined) {
      continue;
    }

    for (const match of row[2].matchAll(/`([a-z0-9-]+)`/g)) {
      if (match[1] && !pages.has(match[1])) {
        pages.set(match[1], row[1]);
      }
    }
  }

  return pages;
}

function docsPage(name: string, pages: ReadonlyMap<string, string>): string {
  const page = globSync(`**/${name}.mdx`, { cwd: DOCS_BLOCKS });

  if (page.length > 0) {
    return `/docs/blocks/${name}`;
  }

  return pages.get(name) ?? "/docs/blocks/sql";
}

// Each export maps to its source file, or undefined for a plain string target.
const packageJsonSchema = v.object({
  exports: v.record(
    v.string(),
    v.union([
      v.pipe(
        v.string(),
        v.transform(() => undefined),
      ),
      v.pipe(
        v.looseObject({ "@better-supabase/source": v.optional(v.string()) }),
        v.transform((target) => target["@better-supabase/source"]),
      ),
    ]),
  ),
});

/** Export subpath to its source file (the `@better-supabase/source` condition). */
function exportsOf(): ReadonlyMap<string, string> {
  const { exports } = v.parse(
    packageJsonSchema,
    JSON.parse(readFileSync(PACKAGE_JSON, "utf-8")),
  );

  return new Map(
    Object.entries(exports).map(([subpath, source]) => [
      subpath,
      source === undefined
        ? ""
        : `packages/better-supabase/${source.replace(/^\.\//, "")}`,
    ]),
  );
}

/**
 * Event types from the module's file rendered next to the outbox. A module that
 * needs options to render (`entitlements` needs a customer column) gets the
 * managed organizations module, which supplies the default.
 */
function eventsOf(module: BlockSql): readonly string[] {
  const attempts = [
    [module.name, "outbox"],
    [module.name, "outbox", "organizations"],
  ];

  for (const names of attempts) {
    try {
      const sql = renderBlocks(names)
        .filter((file) => file.module === module.name)
        .map((file) => file.contents)
        .join("\n");

      const types = [...sql.matchAll(/emit_event\(\s*'([^']+)'/g)].flatMap(
        (match) => (match[1] ? [match[1]] : []),
      );

      return [...new Set(types)].toSorted();
    } catch {
      continue;
    }
  }

  return [];
}

export function buildCatalog(): Catalog {
  const exports = exportsOf();
  const pages = docsPages();

  const blocks = Object.values(SQL_MODULES).map((module): CatalogBlock => {
    const subpath = `./blocks/${module.name}`;
    const reactSource = `packages/registry/items/hooks/use-${module.name}.ts`;

    return {
      name: module.name,
      title: module.title,
      category: categoryOf(module.name),
      description: descriptionOf(module),
      requires: module.requires,
      integrates: worksWith(module),
      modes: module.modes ?? ["managed"],
      events: eventsOf(module),
      subpath: exports.has(subpath)
        ? `better-supabase${subpath.slice(1)}`
        : null,
      react: existsSync(join(ROOT, reactSource))
        ? { item: `@better-supabase/use-${module.name}`, source: reactSource }
        : null,
      docs: docsPage(module.name, pages),
      mapping: (() => {
        const entries = Object.entries(module.names?.tables ?? {});

        const mappable = entries
          .filter(([, t]) => t.app !== undefined)
          .map(([k]) => k);

        const level: "full" | "partial" | "none" =
          entries.length === 0 || mappable.length === 0
            ? "none"
            : mappable.length === entries.length
              ? "full"
              : "partial";

        return { level, tables: mappable };
      })(),
    };
  });

  const presets = PRESET_NAMES.map((name): CatalogPreset => {
    const preset = PRESETS[name];

    return {
      name,
      title: preset.title,
      description: preset.description,
      group: preset.group,
      groupTitle: PRESET_GROUPS[preset.group],
      blocks: resolvePreset(namedPreset(name)).blocks.map(
        (block) => block.name,
      ),
    };
  });

  return { categories: CATEGORIES, blocks, presets };
}

export function formatCatalog(catalog: Catalog): string {
  return `${JSON.stringify(catalog, null, 2)}\n`;
}

const ACCESS_MODELS: readonly PresetAccess[] = [
  "roles",
  "catalog",
  "provider",
  "custom",
];

/**
 * Each manifest's export name and folder: the registry imports every manifest
 * by name from `./<folder>/manifest.ts` and lists the names in
 * `BLOCK_MANIFESTS` in the array's order.
 */
function manifestExports(): ReadonlyMap<
  AnyBlock,
  { name: string; folder: string }
> {
  const registry = readFileSync(join(BLOCKS_SRC, "registry.ts"), "utf-8");

  const folders = new Map(
    [
      ...registry.matchAll(
        /import \{([\w\s,]+)\} from "\.\/([a-z0-9-]+)\/manifest\.ts";/g,
      ),
    ].flatMap(([, imported = "", folder = ""]) =>
      [...imported.matchAll(/\w+/g)].map(([name]) => [name, folder] as const),
    ),
  );

  const list = /BLOCK_MANIFESTS[^=]*= \[([^\]]*)\]/.exec(registry)?.[1] ?? "";

  const names = [...list.matchAll(/(\w+),/g)].flatMap((match) =>
    match[1] ? [match[1]] : [],
  );

  if (names.length !== BLOCK_MANIFESTS.length) {
    throw new Error(
      `build-catalog: read ${String(names.length)} names from BLOCK_MANIFESTS in registry.ts, but it holds ${String(BLOCK_MANIFESTS.length)} manifests.`,
    );
  }

  return new Map(
    BLOCK_MANIFESTS.flatMap((block, index) => {
      const name = names[index] ?? "";
      const folder = folders.get(name);

      return folder === undefined ? [] : [[block, { name, folder }]];
    }),
  );
}

const exportsJsonSchema = v.record(
  v.string(),
  v.object({ types: v.optional(v.array(v.string()), []) }),
);

/** The types each subpath exports, from `api/exports.json`. */
function exportedTypes(): ReadonlyMap<string, readonly string[]> {
  const parsed = v.parse(
    exportsJsonSchema,
    JSON.parse(readFileSync(EXPORTS_JSON, "utf-8")),
  );

  return new Map(
    Object.entries(parsed).map(([subpath, entry]) => [subpath, entry.types]),
  );
}

/**
 * The types a block's subpath exports whose names carry one of its own
 * entities, such as `Task` and `Project`, and whether each takes the extra
 * fields as `F`. `gen` writes a renamed alias for each.
 */
function entityTypesOf(
  block: AnyBlock,
  folder: string,
  types: readonly string[],
): readonly PresetCatalogEntityType[] {
  const renames = block.sql.flatMap((name) =>
    Object.values(SQL_MODULES[name]?.names?.entities ?? {})
      .filter((entity) => entity.global !== true)
      .map((entity) => ({
        from: entityNoun(entity.singular, entity.plural),
        to: entityNoun("bsb_sentinel"),
        cases: ["pascal" as const],
      })),
  );

  if (renames.length === 0) {
    return [];
  }

  const names = entityNames(renames);
  const dir = join(BLOCKS_SRC, folder);

  const sources = existsSync(dir)
    ? readdirSync(dir)
        .filter((file) => file.endsWith(".ts"))
        .map((file) => readFileSync(join(dir, file), "utf-8"))
        .join("\n")
    : "";

  return types
    .filter((type) => names.rename(type) !== type)
    .map((type) =>
      new RegExp(`export (?:interface|type) ${type}<\\s*F\\b`).test(sources)
        ? { name: type, fields: true }
        : { name: type },
    );
}

/**
 * The JSON Schemas of a block's input schemas, by entity key. Fails on a key
 * that names none of the block's entities.
 */
function entitySchemasOf(
  block: AnyBlock,
): Readonly<Record<string, PresetCatalogEntitySchemas>> {
  const known = new Set(
    block.sql.flatMap((name) =>
      Object.keys(SQL_MODULES[name]?.names?.entities ?? {}),
    ),
  );

  return Object.fromEntries(
    Object.entries(block.schemas ?? {}).map(([entity, schemas]) => {
      if (!known.has(entity)) {
        throw new Error(
          `${block.name}: schemas.${entity} names none of its entities (${[...known].join(", ") || "none"})`,
        );
      }

      const converted: {
        -readonly [
          K in keyof PresetCatalogEntitySchemas
        ]: PresetCatalogEntitySchemas[K];
      } = {};

      for (const kind of ENTITY_SCHEMA_KINDS) {
        const schema = schemas[kind];

        if (schema !== undefined) {
          converted[kind] = {
            title: schema.spec.title ?? `${block.name}.${entity}.${kind}`,
            fields: Object.fromEntries(
              Object.entries(schema.spec.fields).map(([name, field]) => {
                const { schema: _, ...plain } = field;

                return [name, plain];
              }),
            ),
            jsonSchema: schema["~standard"].jsonSchema.input({
              target: "draft-2020-12",
            }),
          };

          const name = SCHEMA_EXPORTS.get(schema);

          if (name !== undefined) {
            converted[kind] = { ...converted[kind], export: name };
          }
        }
      }

      const entry: PresetCatalogEntitySchemas = converted;

      return [entity, entry];
    }),
  );
}

function presetManifest(
  block: AnyBlock,
  exported: { name: string; folder: string } | undefined,
  exports: ReadonlyMap<string, string>,
  types: ReadonlyMap<string, readonly string[]>,
): PresetCatalogManifest {
  const subpath = `./blocks/${exported?.folder ?? block.name}`;
  const source = exports.get(subpath);

  const index =
    source === undefined || source === ""
      ? ""
      : readFileSync(join(ROOT, source), "utf-8");

  const reexported =
    exported !== undefined && new RegExp(`\\b${exported.name}\\b`).test(index);

  const entityTypes =
    exported === undefined || !reexported
      ? []
      : entityTypesOf(block, exported.folder, types.get(subpath) ?? []);

  const manifest: PresetCatalogManifest = {
    name: block.name,
    sql: block.sql,
    category: block.category,
    client:
      block.create !== undefined && exported !== undefined && reexported
        ? {
            export: exported.name,
            subpath: `better-supabase${subpath.slice(1)}`,
          }
        : null,
    consumes: block.consumes,
    provides: Object.keys(block.provides).filter(isPortName),
  };

  const parts = Object.keys(block.composes ?? {});

  const composedBy = BLOCK_MANIFESTS.filter((each) =>
    Object.hasOwn(each.composes ?? {}, block.name),
  ).map((each) => each.name);

  const withParts =
    parts.length === 0
      ? manifest
      : { ...manifest, composes: parts, defaults: block.defaults ?? {} };

  const composed =
    composedBy.length === 0 ? withParts : { ...withParts, composedBy };

  const extended =
    block.extension === undefined
      ? composed
      : { ...composed, extension: block.extension };

  const entitySchemas = entitySchemasOf(block);

  const typed =
    entityTypes.length === 0 ? extended : { ...extended, entityTypes };

  const withSchemas =
    Object.keys(entitySchemas).length === 0
      ? typed
      : { ...typed, entitySchemas };

  const eventsType = `${block.name
    .split("-")
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join("")}Events`;

  const withSections =
    manifest.client === null || block.record === undefined
      ? withSchemas
      : { ...withSchemas, record: Object.keys(block.record.writes ?? {}) };

  const withEvents =
    manifest.client !== null &&
    block.events.types.length > 0 &&
    (types.get(subpath) ?? []).includes(eventsType)
      ? {
          ...withSections,
          events: { type: eventsType, types: [...block.events.types] },
        }
      : withSections;

  const wiring = Object.fromEntries(
    (
      ["env", "providers", "routes", "workers", "actions", "schedules"] as const
    ).flatMap((key) => {
      const value = block[key];

      return value === undefined || value.length === 0 ? [] : [[key, value]];
    }),
  );

  const automations = (block.automations ?? []).map((each) => ({
    key: each.key,
    name: each.name,
    trigger: each.trigger,
    subjectType: each.subjectType,
    actions: each.actions.map((action) => action.kind),
    enabled: each.enabled ?? true,
    requires: each.requires ?? [],
  }));

  const wired = { ...withEvents, ...wiring };

  const withAutomations =
    automations.length === 0 ? wired : { ...wired, automations };

  const permissions = Object.fromEntries(
    Object.entries(block.entities ?? {})
      .filter(([, surface]) => surface.permissions !== undefined)
      .map(([entity, surface]) => [entity, { ...surface.permissions }]),
  );

  const lists = Object.fromEntries(
    Object.entries(block.entities ?? {}).flatMap(([entity, surface]) => {
      const list = listSurfaceOf(surface);

      return list === undefined ? [] : [[entity, list]];
    }),
  );

  const withPermissions =
    Object.keys(permissions).length === 0
      ? withAutomations
      : { ...withAutomations, entityPermissions: permissions };

  const withLists =
    Object.keys(lists).length === 0
      ? withPermissions
      : { ...withPermissions, entityLists: lists };

  const apis = Object.fromEntries(
    Object.entries(block.entities ?? {}).flatMap(([entity, surface]) =>
      surface.api === undefined ? [] : [[entity, { ...surface.api }]],
    ),
  );

  return Object.keys(apis).length === 0
    ? withLists
    : { ...withLists, entityApis: apis };
}

type EntityList = NonNullable<PresetCatalogManifest["entityLists"]>[string];

/** The list names an entity declares, or undefined when it declares none. */
function listSurfaceOf(surface: EntitySurface): EntityList | undefined {
  const list: { -readonly [K in keyof EntityList]: EntityList[K] } = {};

  if (surface.sorts !== undefined) {
    list.sorts = surface.sorts;
  }

  if (surface.facets !== undefined) {
    list.facets = surface.facets;
  }

  if (surface.filters !== undefined) {
    list.filters = surface.filters;
  }

  if (surface.search !== undefined) {
    list.search = surface.search;
  }

  return Object.keys(list).length === 0 ? undefined : list;
}

const isPortName = (name: string): name is PortName =>
  PORT_NAMES.some((port) => port === name);

function presetBlock(module: BlockSql): PresetCatalogBlock {
  const manifest = BLOCK_MANIFESTS.find((each) =>
    each.sql.includes(module.name),
  );

  if (manifest === undefined) {
    throw new Error(
      `build-catalog: no block manifest installs the "${module.name}" module; add it to one's \`sql\`.`,
    );
  }

  const requires = module.dependencies?.({}) ?? module.requires;

  const byAccess = Object.fromEntries(
    ACCESS_MODELS.flatMap((model) => {
      const needs = module.dependencies?.({
        modules: { permissions: { model } },
      });

      return needs === undefined || needs.join(",") === requires.join(",")
        ? []
        : [[model, needs]];
    }),
  );

  const clashes = PRESET_TENANT_NAMES.filter(
    (tenant) => tenantNameClashes(module, tenant, SQL_MODULES).length > 0,
  );

  let block: PresetCatalogBlock = {
    name: module.name,
    title: module.title,
    category: manifest.category,
    requires,
    integrates: worksWith(module),
    manifest: manifest.name,
  };

  if (module.scopes !== undefined) {
    block = { ...block, scopes: module.scopes };
  }

  const contributes = Object.keys(module.contributes ?? {});

  if (contributes.length > 0) {
    block = { ...block, contributes };
  }

  const links = module.names?.links ?? [];

  if (links.length > 0) {
    block = { ...block, links };
  }

  const reads = module.names?.reads ?? [];

  if (reads.length > 0) {
    block = { ...block, reads };
  }

  if (module.seeds !== undefined) {
    block = { ...block, seeds: { variants: module.seeds.variants ?? [] } };
  }

  if (clashes.length > 0) {
    block = { ...block, tenantNameClashes: clashes };
  }

  const entities = Object.entries(module.names?.entities ?? {}).map(
    ([key, spec]) =>
      [key, withSearchDefault(spec, manifest.entities ?? {})] as const,
  );

  if (entities.length > 0) {
    block = {
      ...block,
      entities: {
        specs: Object.fromEntries(entities),
        tables: Object.fromEntries(
          entities.flatMap(([, entity]) => {
            const table =
              entity.table === undefined
                ? undefined
                : module.names?.tables[entity.table];

            return entity.table === undefined || table === undefined
              ? []
              : [[entity.table, { name: table.name, columns: table.columns }]];
          }),
        ),
        keys: isOperationModule(module.name)
          ? { ...moduleOperations(module.name) }
          : {},
      },
    };
  }

  return Object.keys(byAccess).length === 0
    ? block
    : { ...block, requiresByAccess: byAccess };
}

const REGISTRY_FILE = join(ROOT, "packages/registry/registry.json");

const names = v.union([
  v.pipe(
    v.string(),
    v.transform((name) => [name]),
  ),
  v.array(v.string()),
]);

const registrySchema = v.object({
  items: v.array(
    v.looseObject({
      name: v.string(),
      title: v.string(),
      files: v.optional(
        v.array(
          v.looseObject({ path: v.string(), target: v.optional(v.string()) }),
        ),
        [],
      ),
      envVars: v.optional(v.record(v.string(), v.string())),
      meta: v.object({
        block: names,
        frameworks: v.array(v.string()),
        platforms: v.array(v.picklist(["web", "native"])),
        preset: v.optional(v.string()),
      }),
    }),
  ),
});

/** The shadcn registry's glue items, by the blocks they serve. */
function glueItems(): PresetGlueItem[] {
  const { items } = v.parse(
    registrySchema,
    JSON.parse(readFileSync(REGISTRY_FILE, "utf-8")),
  );

  return items.map((item) => {
    const glue = {
      name: item.name,
      title: item.title,
      blocks: item.meta.block,
      frameworks: item.meta.frameworks,
      platforms: item.meta.platforms,
      targets: item.files.map((file) => file.target ?? file.path),
    } satisfies PresetGlueItem;

    const envVars = Object.keys(item.envVars ?? {});

    const withEnv = envVars.length === 0 ? glue : { ...glue, envVars };

    return item.meta.preset === undefined
      ? withEnv
      : { ...withEnv, preset: item.meta.preset };
  });
}

/**
 * The name each block input schema is exported under from its block's subpath,
 * so `gen api` can import it. A schema the subpath doesn't export has none.
 */
async function schemaExportsOf(): Promise<ReadonlyMap<unknown, string>> {
  const exports = exportsOf();
  const found = manifestExports();
  const names = new Map<unknown, string>();

  for (const block of BLOCK_MANIFESTS) {
    const schemas = new Set<unknown>(
      Object.values(block.schemas ?? {}).flatMap((entity) =>
        ENTITY_SCHEMA_KINDS.flatMap((kind) => entity[kind] ?? []),
      ),
    );

    const source = exports.get(
      `./blocks/${found.get(block)?.folder ?? block.name}`,
    );

    if (schemas.size === 0 || source === undefined || source === "") {
      continue;
    }

    const loaded: unknown = await import(join(ROOT, source));

    if (!isRecord(loaded)) {
      continue;
    }

    for (const [name, value] of Object.entries(loaded)) {
      if (schemas.has(value) && !names.has(value)) {
        names.set(value, name);
      }
    }
  }

  return names;
}

const SCHEMA_EXPORTS = await schemaExportsOf();

export function buildPresetCatalog(): PresetCatalog {
  const exports = exportsOf();
  const found = manifestExports();
  const types = exportedTypes();

  return {
    blocks: Object.values(SQL_MODULES).map(presetBlock),
    manifests: BLOCK_MANIFESTS.map((block) =>
      presetManifest(block, found.get(block), exports, types),
    ),
    glue: glueItems(),
  };
}

export function formatPresetCatalog(catalog: PresetCatalog): string {
  return [
    "// Generated by scripts/build-catalog.ts from SQL_MODULES and the block",
    "// manifests. Do not edit; run `pnpm regen catalog`.",
    'import type { PresetCatalog } from "./catalog-types.ts";',
    "",
    `export const PRESET_CATALOG: PresetCatalog = ${JSON.stringify(catalog, null, 2)};`,
    "",
  ].join("\n");
}

/**
 * The block catalog in its own module, so the entries that only need
 * `PRESET_CATALOG` (config, testing) don't carry the descriptions.
 */
export function formatBlockCatalog(blockCatalog: Catalog): string {
  return [
    "// Generated by scripts/build-catalog.ts from the block manifests and SQL",
    "// modules. Do not edit; run `pnpm regen catalog`.",
    'import type { BlockCatalog } from "./catalog-types.ts";',
    "",
    `export const BLOCK_CATALOG: BlockCatalog = ${JSON.stringify(blockCatalog, null, 2)};`,
    "",
  ].join("\n");
}

// Turbo runs `catalog` (a dependency of knip and the marketing tasks) and
// `catalog:check` in the same pass, so rewriting an unchanged file could let the
// check, or a typecheck, read it while it is empty.
function writeIfChanged(file: string, contents: string): void {
  if (!existsSync(file) || readFileSync(file, "utf-8") !== contents) {
    writeFileSync(file, contents);
  }
}

if (import.meta.main) {
  try {
    const presetCatalog = buildPresetCatalog();
    const preset = formatPresetCatalog(presetCatalog);
    const blockCatalog = buildCatalog();
    const blocksFile = formatBlockCatalog(blockCatalog);
    const nameSets = formatNameRegistry(Object.values(SQL_MODULES));
    const hintCodes = blockHints(BLOCK_MANIFESTS, BLOCKS_SRC);
    const hints = formatBlockHints(hintCodes);

    const hintMessages = formatBlockHintMessages(
      blockHintMessages(BLOCK_MANIFESTS, hintCodes),
    );

    if (argv.includes("--check")) {
      if (readFileSync(PRESET_CATALOG_FILE, "utf-8") !== preset) {
        console.error(
          "build-catalog: src/preset/catalog.generated.ts is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      if (readFileSync(BLOCK_CATALOG_FILE, "utf-8") !== blocksFile) {
        console.error(
          "build-catalog: src/preset/block-catalog.generated.ts is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      if (readFileSync(NAME_REGISTRY_FILE, "utf-8") !== nameSets) {
        console.error(
          "build-catalog: src/blocks/name-registry.generated.ts is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      if (readFileSync(HINT_CODES_FILE, "utf-8") !== hints) {
        console.error(
          "build-catalog: src/blocks/hint-codes.generated.ts is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      if (readFileSync(HINT_MESSAGES_FILE, "utf-8") !== hintMessages) {
        console.error(
          "build-catalog: src/blocks/messages/hint-messages.generated.ts is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      if (!adoptableTablesCurrent(readFileSync(OWN_SCHEMAS_PAGE, "utf-8"))) {
        console.error(
          "build-catalog: the adoptable tables on blocks/own-schemas.mdx are stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      const matrix = readFileSync(MATRIX_PAGE, "utf-8");

      if (
        withModuleMatrix(matrix) !== matrix ||
        !matrix.includes(moduleMatrix())
      ) {
        console.error(
          "build-catalog: the module matrix on blocks/index.mdx is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      const report = readFileSync(ENTITY_MATRIX_PAGE, "utf-8");

      if (
        withEntityMatrix(report) !== report ||
        !report.includes(entityMatrix())
      ) {
        console.error(
          "build-catalog: docs/agents/entity-matrix.md is stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }

      const automationsPage = readFileSync(AUTOMATIONS_PAGE, "utf-8");

      if (
        withDefaultAutomations(automationsPage, presetCatalog) !==
          automationsPage ||
        !automationsPage.includes(defaultAutomations(presetCatalog))
      ) {
        console.error(
          "build-catalog: the default automations on automations.mdx are stale; run `pnpm regen catalog`.",
        );
        exit(1);
      }
    } else {
      writeIfChanged(PRESET_CATALOG_FILE, preset);
      writeIfChanged(BLOCK_CATALOG_FILE, blocksFile);
      writeIfChanged(NAME_REGISTRY_FILE, nameSets);
      writeIfChanged(HINT_CODES_FILE, hints);
      mkdirSync(dirname(HINT_MESSAGES_FILE), { recursive: true });
      writeIfChanged(HINT_MESSAGES_FILE, hintMessages);
      mkdirSync(dirname(CATALOG_FILE), { recursive: true });
      writeIfChanged(CATALOG_FILE, formatCatalog(blockCatalog));

      const page = withAdoptableTables(readFileSync(OWN_SCHEMAS_PAGE, "utf-8"));

      if (page === undefined) {
        throw new Error(
          "build-catalog: blocks/own-schemas.mdx lost its adoptable-tables markers.",
        );
      }

      writeIfChanged(OWN_SCHEMAS_PAGE, page);

      for (const [file, updated] of [
        [MATRIX_PAGE, withModuleMatrix(readFileSync(MATRIX_PAGE, "utf-8"))],
        [
          ENTITY_MATRIX_PAGE,
          withEntityMatrix(readFileSync(ENTITY_MATRIX_PAGE, "utf-8")),
        ],
        [
          AUTOMATIONS_PAGE,
          withDefaultAutomations(
            readFileSync(AUTOMATIONS_PAGE, "utf-8"),
            presetCatalog,
          ),
        ],
      ] as const) {
        if (updated === undefined) {
          throw new Error(`build-catalog: ${file} lost its generated markers.`);
        }

        writeIfChanged(file, updated);
      }
    }
  } catch (error) {
    console.error(error instanceof Error ? error.message : error);
    exit(1);
  }
}
