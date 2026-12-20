import { posix } from "node:path";

import type { EntityApiOperation } from "../../blocks/index.ts";
import type {
  ResolvedConfig,
  EntityApiEntityConfig,
} from "../../config/index.ts";
import type { PresetCatalogManifest } from "../../preset/index.ts";

import {
  ENTITY_API_OPERATIONS,
  ENTITY_API_PLACEHOLDERS,
} from "../../blocks/index.ts";
import { blockEntities } from "../../config/index.ts";
import { PRESET_CATALOG } from "../../preset/index.ts";
import { CliError } from "../core/errors.ts";
import { camelOf } from "./renamed-blocks.ts";
import { q } from "./shared.ts";

/** One input schema of an entity, as the catalog carries it. */
export type PresetCatalogInputSchema = NonNullable<
  NonNullable<PresetCatalogManifest["entitySchemas"]>[string]["input"]
>;

export type ApiConfig = Pick<
  ResolvedConfig,
  "blocks" | "blockNames" | "output" | "gen" | "root"
>;

/** The list surface of an entity, as its block manifest declares it. */
export interface ApiListSurface {
  readonly sorts: readonly string[];
  readonly facets: readonly string[];
  readonly filters: readonly string[];
  readonly search: boolean | readonly string[];
}

/** One entity of `gen.entityApi`, resolved against its installed block. */
export interface ResolvedApiEntity {
  /** `contracts.contract`. */
  readonly entity: string;
  readonly instance: string;
  readonly entityKey: string;
  /** The singular noun under the config's names, in snake case. */
  readonly singular: string;
  /** The collection's path segment under `basePath`. */
  readonly path: string;
  /** The file stem and tool prefix, such as `contracts`. */
  readonly name: string;
  /** The property under `db` that holds the block's client. */
  readonly client: string;
  /** The block's subpath and the manifest it exports. */
  readonly subpath: string;
  readonly manifest: string;
  readonly operations: readonly EntityApiOperation[];
  /** The call after `db.<client>.` of each operation, placeholders filled in. */
  readonly calls: Readonly<Partial<Record<EntityApiOperation, string>>>;
  /** The declared call templates, for an emitter with other fills. */
  readonly templates: Readonly<Partial<Record<EntityApiOperation, string>>>;
  /** Whether each operation's call names the caller's tenant. */
  readonly tenant: Readonly<Partial<Record<EntityApiOperation, boolean>>>;
  /**
   * The permission key each operation checks, from the manifest's
   * `entities.<key>.permissions` (`read` for list and get). An operation the
   * block declares no key for is missing.
   */
  readonly permissions: Readonly<Partial<Record<EntityApiOperation, string>>>;
  readonly list: ApiListSurface | undefined;
  readonly input: PresetCatalogInputSchema | undefined;
  readonly change: PresetCatalogInputSchema | undefined;
  /** Declared public payload projection, when the block provides one. */
  readonly output?: PresetCatalogInputSchema | undefined;
}

export const invalid = (message: string): CliError =>
  new CliError("config_invalid", `gen.entityApi: ${message}`);

function manifestOf(
  config: ApiConfig,
  block: string,
): PresetCatalogManifest | undefined {
  return PRESET_CATALOG.manifests.find(
    (manifest) =>
      (manifest.name === block || manifest.sql.includes(block)) &&
      manifest.sql.some((module) => config.blockNames.includes(module)),
  );
}

/** What each placeholder of a call becomes in a generated route. */
const FILLS: Readonly<Record<string, string>> = {
  $id: "id",
  $body: "body.data",
  $query: "query.value",
  $tenant: "tenant",
};

/** What each operation's call must use. */
const NEEDS: Readonly<Record<EntityApiOperation, readonly string[]>> = {
  list: ["$query"],
  get: ["$id"],
  create: ["$body"],
  update: ["$id", "$body"],
  delete: ["$id"],
};

function fill(
  entity: string,
  operation: EntityApiOperation,
  call: string,
): string {
  const used: readonly string[] = call.match(/\$[a-z]+/g) ?? [];
  const unknown = used.find((each) => !ENTITY_API_PLACEHOLDERS.includes(each));

  if (unknown !== undefined) {
    throw invalid(
      `${entity}: the ${operation} call \`${call}\` uses ${unknown}; use ${ENTITY_API_PLACEHOLDERS.join(", ")}.`,
    );
  }

  const missing = NEEDS[operation].find((each) => !used.includes(each));

  if (missing !== undefined) {
    throw invalid(
      `${entity}: the ${operation} call \`${call}\` needs ${missing}.`,
    );
  }

  return fillCall(call, FILLS);
}

/** A call template with its placeholders replaced by `fills`. */
export function fillCall(
  template: string,
  fills: Readonly<Record<string, string>>,
): string {
  return template.replaceAll(/\$[a-z]+/g, (token) => fills[token] ?? token);
}

const kebab = (name: string): string => name.replaceAll("_", "-");

/** Resolves one entry of `gen.entityApi.entities`, or says what is missing. */
export function resolveApiEntity(
  config: ApiConfig,
  entry: string | EntityApiEntityConfig,
): ResolvedApiEntity {
  const options: EntityApiEntityConfig =
    typeof entry === "string" ? { entity: entry } : entry;

  const [instance = "", entityKey = ""] = options.entity.split(".");

  if (instance === "" || entityKey === "") {
    throw invalid(
      `"${options.entity}" is not \`<instance>.<entity>\`, such as \`contracts.contract\`.`,
    );
  }

  const manifest = manifestOf(config, instance);

  if (manifest === undefined) {
    throw invalid(
      `${options.entity}: the block "${instance}" is not installed. Add it to \`blocks\`.`,
    );
  }

  if (manifest.client === null) {
    throw invalid(
      `${options.entity}: the ${manifest.name} block has no TypeScript client to call.`,
    );
  }

  const declared = manifest.entityApis?.[entityKey];

  if (declared === undefined) {
    throw invalid(
      `${options.entity}: the ${manifest.name} block declares no \`api\` for "${entityKey}" (entities.${entityKey}.api in its manifest).`,
    );
  }

  const available = ENTITY_API_OPERATIONS.filter(
    (operation) => declared[operation] !== undefined,
  );

  const operations = options.operations ?? available;

  const undeclared = operations.find(
    (operation) => !available.includes(operation),
  );

  if (undeclared !== undefined) {
    throw invalid(
      `${options.entity}: the block declares no ${undeclared} call. Use ${available.join(", ")}.`,
    );
  }

  const schemas = manifest.entitySchemas?.[entityKey];
  const input = schemas?.input;
  const change = schemas?.change;
  const output = schemas?.output;

  const needsSchema = (
    operation: EntityApiOperation,
    schema: PresetCatalogInputSchema | undefined,
    kind: string,
  ): void => {
    if (operations.includes(operation) && schema?.export === undefined) {
      throw invalid(
        `${options.entity}: ${operation} needs the entity's exported \`${kind}\` schema (schemas.${entityKey}.${kind} in the block manifest).`,
      );
    }
  };

  needsSchema("create", input, "input");
  needsSchema("update", change, "change");

  if (
    operations.some((operation) => operation !== "delete") &&
    output === undefined
  ) {
    throw invalid(
      `${options.entity}: read and write responses need the entity's public \`output\` projection (schemas.${entityKey}.output in the block manifest).`,
    );
  }

  const declaredList = manifest.entityLists?.[entityKey];

  if (operations.includes("list") && declaredList === undefined) {
    throw invalid(
      `${options.entity}: list needs the entity's list surface (sorts, facets, filters or search).`,
    );
  }

  const named = blockEntities(manifest.sql[0] ?? instance, config.blocks).find(
    (each) => each.key === entityKey,
  );

  const singular = named?.to.singular ?? entityKey;
  const path = options.path ?? kebab(named?.to.plural ?? `${entityKey}s`);

  const calls = Object.fromEntries(
    operations.map((operation) => [
      operation,
      fill(options.entity, operation, declared[operation] ?? ""),
    ]),
  );

  const templates = Object.fromEntries(
    operations.map((operation) => [operation, declared[operation] ?? ""]),
  );

  const tenant = Object.fromEntries(
    operations.map((operation) => [
      operation,
      (declared[operation] ?? "").includes("$tenant"),
    ]),
  );

  const verbs = manifest.entityPermissions?.[entityKey] ?? {};

  const permissions = Object.fromEntries(
    operations.flatMap((operation) => {
      const key =
        verbs[operation === "list" || operation === "get" ? "read" : operation];

      return key === undefined ? [] : [[operation, key]];
    }),
  );

  return {
    entity: options.entity,
    instance,
    entityKey,
    singular,
    path,
    name: path,
    client: camelOf(instance),
    subpath: manifest.client.subpath,
    manifest: manifest.client.export,
    operations,
    calls,
    templates,
    tenant,
    permissions,
    list:
      declaredList === undefined
        ? undefined
        : {
            sorts: declaredList.sorts ?? [],
            facets: declaredList.facets ?? [],
            filters: declaredList.filters ?? declaredList.facets ?? [],
            search: declaredList.search ?? false,
          },
    input,
    change,
    ...(output === undefined ? {} : { output }),
  };
}

/** Every entity of `gen.entityApi`; their paths must be distinct. */
export function resolveApiEntities(
  config: ApiConfig,
): readonly ResolvedApiEntity[] {
  const entries = config.gen.entityApi?.entities ?? [];
  const resolved = entries.map((entry) => resolveApiEntity(config, entry));
  const seen = new Set<string>();

  for (const each of resolved) {
    if (seen.has(each.path)) {
      throw invalid(
        `two entities are served at "${each.path}"; set \`path\` on one of them.`,
      );
    }

    seen.add(each.path);
  }

  return resolved;
}

/** One file an emitter writes. `editable` files belong to the app once edited. */
export interface ApiFile {
  readonly path: string;
  readonly contents: string;
  readonly editable: boolean;
}

/** What an emitter of `gen api` is given. */
export interface EntityApiContext {
  readonly config: ApiConfig;
  readonly entities: readonly ResolvedApiEntity[];
  /** The path the collections hang off, without a trailing slash. */
  readonly basePath: string;
  /** The folder of the list queries, the OpenAPI module and the tools. */
  readonly dir: string;
  readonly appDir: string;
  readonly server: { readonly module: string; readonly export: string };
  readonly info: { readonly title: string; readonly version: string };
}

/**
 * One output of `gen api`. An adapter for another framework (Hono, SvelteKit)
 * is one more emitter that reads the same resolved entities. A new breaking
 * contract needs a new `apiVersion`.
 */
export interface EntityApiEmitter {
  readonly apiVersion: 1;
  readonly id: string;
  render(context: EntityApiContext): readonly ApiFile[];
}

/** The header of a file the app owns once it edits it. */
export const editableHeader = (entity: string): string =>
  `// Written by \`better-supabase gen api\` for ${entity}. This file is yours: edit it, and \`gen api\` keeps your version once the hash below no longer matches.`;

/** The header of a file `gen api` always rewrites. */
export const API_GENERATED_HEADER =
  "// @generated by better-supabase gen api. Do not edit; run `better-supabase gen api` instead.";

/** An import path from `from`'s folder to the module at `to`, without `.ts`. */
export function relativeImport(from: string, to: string): string {
  const path = posix.relative(posix.dirname(from), to).replace(/\.ts$/, "");

  return path.startsWith(".") ? path : `./${path}`;
}

export const listExport = (entity: ResolvedApiEntity): string =>
  `${camelOf(entity.name)}List`;

export const listModule = (
  context: EntityApiContext,
  entity: ResolvedApiEntity,
): string => posix.join(context.dir, `${entity.name}.list.ts`);

const names = (list: readonly string[]): string =>
  `[${list.map(q).join(", ")}]`;

/** `<dir>/<name>.list.ts`: the list query over the entity's declared surface. */
export const LIST_QUERY: EntityApiEmitter = {
  apiVersion: 1,
  id: "list",
  render: (context) =>
    context.entities.flatMap((entity): ApiFile[] => {
      const { list } = entity;

      if (list === undefined || !entity.operations.includes("list")) {
        return [];
      }

      const search =
        typeof list.search === "boolean"
          ? String(list.search)
          : names(list.search);

      return [
        {
          path: listModule(context, entity),
          editable: false,
          contents: [
            API_GENERATED_HEADER,
            'import { defineEntityListQuery } from "better-supabase/list";',
            "",
            `/** The list query of \`${entity.entity}\`: \`q\`, \`sort\`, \`limit\`, \`after\` and one parameter per filter. */`,
            `export const ${listExport(entity)} = defineEntityListQuery(`,
            "  {",
            `    sorts: ${names(list.sorts)},`,
            `    facets: ${names(list.facets)},`,
            `    filters: ${names(list.filters)},`,
            `    search: ${search},`,
            "  },",
            `  { entity: ${q(entity.entity)} },`,
            ");",
            "",
          ].join("\n"),
        },
      ];
    }),
};

/** The schema imports of an entity's create and update. */
export function schemaImports(
  entity: ResolvedApiEntity,
  operations: readonly EntityApiOperation[],
): { readonly lines: readonly string[]; readonly consts: readonly string[] } {
  const wanted = [
    ...(operations.includes("create") && entity.input?.export
      ? [{ name: "input", schema: entity.input.export }]
      : []),
    ...(operations.includes("update") && entity.change?.export
      ? [{ name: "change", schema: entity.change.export }]
      : []),
  ];

  if (wanted.length === 0) {
    return { lines: [], consts: [] };
  }

  return {
    lines: [
      'import { entityWireSchema } from "better-supabase/blocks";',
      `import { ${[...new Set(wanted.map((each) => each.schema))].toSorted().join(", ")} } from ${q(entity.subpath)};`,
    ],
    consts: wanted.map(
      (each) => `const ${each.name} = entityWireSchema(${each.schema});`,
    ),
  };
}

export const serverImport = (server: EntityApiContext["server"]): string =>
  server.export === "bsb"
    ? `import { bsb } from ${q(server.module)};`
    : `import { ${server.export} as bsb } from ${q(server.module)};`;

/** The lines that read and check the JSON body against `schema`. */
export const bodyLines = (schema: string, label: string): readonly string[] => [
  "    const json: unknown = await request.json().catch(() => undefined);",
  `    const body = await validate(${schema}, json, ${q(label)});`,
  "",
  "    if (!body.ok) {",
  "      return body;",
  "    }",
  "",
];

/** The JSON Schema of one input, without its `$schema`. */
export function bodySchema(
  schema: PresetCatalogInputSchema,
): Record<string, unknown> {
  const { $schema: _, ...rest } = schema.jsonSchema;

  return rest;
}
