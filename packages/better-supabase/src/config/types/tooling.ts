import type { EntityPage } from "../../list/entity-page.ts";
import type { OfflinePack } from "../../powersync/pack.ts";
import type { GEN_TASKS, INTEGRATION_NAMES, SKILLS_AGENTS } from "../names.ts";

/** A docs UI `spec emit --ui` writes next to an OpenAPI document. */
export type SpecUiName =
  | "scalar"
  | "swagger"
  | "redoc"
  | "elements"
  | "rapidoc";

/** One document `better-supabase spec emit` writes. */
export interface SpecOutputConfig {
  /** A format id: `openapi`, `asyncapi` or `arazzo`. */
  readonly format: string;
  /** Defaults to the format's default version, e.g. `3.1` for OpenAPI. */
  readonly version?: string;
  /** File to write, relative to the root. Defaults to the format's file name. */
  readonly file?: string;
  /** Overlay files (JSON or YAML), applied in order. */
  readonly overlays?: readonly string[];
  /** Defaults to `yaml` when `file` ends in `.yaml` or `.yml`, otherwise `json`. */
  readonly serialize?: "json" | "yaml";
  /**
   * Also writes a reference page (`openapi.html` for `openapi.json`) next to
   * OpenAPI outputs.
   */
  readonly ui?: SpecUiName;
}

export interface SpecsConfig {
  /**
   * Module exporting a `defineApi()` result (or a function returning one) as
   * `api` or default.
   */
  readonly entry?: string;
  /** The documents to write. Defaults to one OpenAPI document. */
  readonly outputs?: readonly SpecOutputConfig[];
  /**
   * The lowest severity that fails `spec emit`, `check` and `validate`.
   * Defaults to `error`.
   */
  readonly failOn?: "error" | "warning" | "never";
  /**
   * Also write the diagnostics manifest (JSON) to this file, like `spec
   * --manifest`.
   */
  readonly manifest?: string;
}

/** A step `better-supabase gen` runs. */
export type GenTask = (typeof GEN_TASKS)[number];

/** Which block functions get a wrapper in the API schema. */
export interface GenApiConfig {
  /**
   * `"all"` (the default) wraps every function the roles may execute. `"used"`
   * wraps only the functions the workspace sources name, the ones a block's
   * TypeScript client calls and `exposeAlso`, so PostgREST's schema cache stays
   * small. Wrappers need `sql.api` or a block's `api`.
   */
  readonly expose?: "all" | "used";
  /** Function names that keep a wrapper under `expose: "used"`. */
  readonly exposeAlso?: readonly string[];
  /**
   * Add the block API schemas that `schemas` doesn't list to the generated
   * `database.types.ts`, so `client.schema("api").rpc(...)` is typed. Defaults
   * to `true`; set `false` to keep them out.
   */
  readonly types?: boolean;
}

export interface GenConfig {
  /** Which block functions the API schema wraps (`sql.api`). */
  readonly api?: GenApiConfig;
  /**
   * The steps `better-supabase gen` runs, in this order: `types` (the generated
   * modules and `generators`), `sql` (`upgrade`), `spec` (`spec emit`), `seed`
   * and `env`. Without a list, `types` runs, plus `sql` when `blocks` or
   * `realtime.policies` is set, and `spec` and `seed` when their entry file
   * exists. `env` runs only when listed, because it needs the local stack. A
   * listed step always runs.
   */
  readonly tasks?: readonly GenTask[];
  /** Milliseconds between checks in `gen --watch` and `spec emit --watch`. */
  readonly watchInterval?: number;
  /**
   * Serves the schema types through the TypeScript 7.1 content mapper instead
   * of writing them. `gen` then writes a slim `generated.ts` with the runtime
   * values and a `schema.bsb` next to it, and no `database.types.ts`. The app
   * still imports from `./generated`. Needs a `contentMappers` entry in
   * `tsconfig.json` and `tsc --runExternalCode`. Defaults to `false`.
   */
  readonly contentMapper?: boolean;
  /**
   * Writes one module per table, `tables/<table>.ts`, next to `generated.ts`,
   * and leaves the tables out of `generated.meta.js`. Each module exports the
   * table's runtime metadata, so a page imports `customers` from
   * `tables/customers` and carries that table only. `generated.ts` imports them
   * all for the server and adds `clientSchema`, a schema that registers the
   * tables a client uses (`bsb.table(customers)`), for a browser client without
   * a table registry. `hooks.ts` reads through `bsb.table`. Defaults to `true`;
   * `false` writes the single module.
   */
  readonly tableModules?: boolean;
  /**
   * How the server schema loads table modules. `lazy` (the default when
   * `tableModules` is on) imports each table on the first repository call and
   * loads function metadata on the first `rpc` call. `eager` imports every
   * table from the server schema module.
   */
  readonly serverTables?: "lazy" | "eager";
  /**
   * Includes Postgres `COMMENT ON TABLE` and `COMMENT ON COLUMN` prose as
   * `description` fields inside generated table metadata (`tables/*.ts` and
   * `generated.meta.js`). Set to `false` to keep runtime bundles smaller while
   * keeping `@deprecated` flags. Defaults to `true`.
   */
  readonly descriptions?: boolean;
  /**
   * Writes `enums.ts` and `columns.ts` next to `generated.ts`. `enums.ts` holds
   * every enum and CHECK value list as a constant array and its union type.
   * `columns.ts` holds one constant per table, mapping each column's row name
   * to its database name. Neither imports anything, so a browser form or a
   * script reads them without the runtime package. Defaults to `false`.
   */
  readonly constants?: boolean;
  /**
   * Writes one module per block instance, `blocks/<instance>.ts`, with that
   * instance's config slice, and `blocks/permissions.ts` with the permission
   * keys. `blocks.config.ts` composes the slices for the server. A record file
   * imports the slices of the blocks it binds and `blocks/permissions.ts`, so a
   * page that imports a record loads those instances and no others. A browser
   * client passes the slices it uses to `createClient({ blocks })`. Defaults to
   * `true`; `false` writes `blockConfig` as one object.
   */
  readonly blockModules?: boolean;
  /** Emit `functions.ts` with one typed wrapper per callable SQL function. */
  readonly functionWrappers?: boolean;
  /** Emit payload types and JSON Schemas for installed block and app events. */
  readonly events?: boolean;
  /**
   * Writes the permission catalog of the installed blocks as a migration
   * (`<stamp>_better_supabase_permission_catalog.sql`): a row for every key the
   * blocks check or their entities declare, and the default grants of the
   * `owner`, `admin` and `member` roles, so a new block's pages don't answer
   * 403 until a hand-written migration runs. It also writes
   * `permission-scopes.ts` with `apiKeyScopes` and `oauthScopes`, the keys an
   * API key or an OAuth client may hold. Needs `blocks.permissions.model:
   * "catalog"` with the managed tables. Defaults to `false` (ADR 0799).
   */
  readonly permissionCatalog?: boolean;
  /**
   * Generates from entity page descriptors (`defineEntityPage` in
   * `better-supabase/list`): for each page, `pages/<name>.list.ts` with the
   * list query over the entity's declared sorts, facets, filters and search,
   * the `/api/<name>/list` route handler, a migration with the indexes those
   * sorts and facets need, and `scale_list_<name>.test.sql` (ADR 0859). Needs
   * the entity's block installed. Lanes M2 to M4 add columns, forms, seed rows
   * and navigation to the same descriptors.
   */
  readonly entityPages?: EntityPagesGen;
  /**
   * What `better-supabase gen api` writes for block entities (ADR 1333): REST
   * route handlers that call the block's client as the caller, an OpenAPI 3.2
   * document with Problem Details errors, and MCP tool definitions. The routes
   * and tools are the app's code: `gen api` rewrites a file only while its
   * `@bsb-hash` line matches its body, so an edited file is kept. Each entity
   * must declare `api` in its block manifest.
   */
  readonly entityApi?: EntityApiGen;
  /**
   * Block instances the browser client wires: `gen` writes `blocks.client.ts`
   * with `clientBlocks`, a `defineBlocks` set over only these instances, so
   * `createClient(app.blocks(clientBlocks))` has `db.<instance>` without
   * importing every installed block. Without it, the browser gets no block
   * `db`; client components build a block's controller from `blockConfig`
   * (`blocks.config.ts`). A renamed instance can't be listed.
   */
  readonly clientBlocks?: readonly string[];
  /**
   * Named subsets of the installed instances for the server: `gen` writes
   * `blocks.<name>.ts` with `<name>Blocks`, a `defineBlocks` set over only
   * those instances, so a route that builds its server from it
   * (`createServer(app.blocks(coreBlocks))`) bundles those blocks and not the
   * rest of `blocks.generated.ts`. `gen` fails when a listed block requires a
   * port no listed block provides. A renamed instance can't be listed.
   */
  readonly serverBlocks?: Readonly<Record<string, readonly string[]>>;
  /**
   * Writes PowerSync sync streams for these block instances:
   * `sync-streams.yaml` and `schema.ts` in `out`, and a migration that adds
   * their tables to the `powersync` publication. Runs as the `powersync` task,
   * and as `better-supabase powersync streams`.
   */
  readonly powersync?: PowerSyncGenConfig;
  /**
   * Which relations `database.types.ts` includes. `tables.only` lists table,
   * view and foreign-table names (`customers` or `public.customers`). Anything
   * else is left out, so an app that never reads block-internal tables does not
   * type them.
   */
  readonly types?: {
    readonly tables?: { readonly only?: readonly string[] };
    /**
     * Explicit default schema for the generated TypeScript `DefaultSchema`
     * alias in `database.types.ts`. Unset keeps `supabase gen types`'s
     * default.
     */
    readonly defaultSchema?: string;
    /**
     * More files that get a copy of `database.types.ts`, relative to the
     * project root, for apps in a monorepo that read the same types (a web app
     * and a native app, or a shared package). `gen --check` fails when a copy
     * is stale. The file is self-contained, so a copy needs nothing beside it.
     */
    readonly also?: readonly string[];
  };
}

export interface PowerSyncGenConfig {
  /**
   * The block instances to sync, by their key in `blocks`: instances of
   * `notifications`, `attachments`, `memberships`, `teams`, `profiles` and the
   * care blocks `observations`, `medications` and `activities` (progress notes
   * only). A care instance needs the roles access model: its rows sync to the
   * roles that hold its `read` permission.
   */
  readonly instances?: readonly string[];
  /**
   * Offline packs (`definePack` from `better-supabase/powersync`), each
   * compiled to one sync stream that keeps to the rows the tables' select
   * policies let the user read (ADR 1332).
   */
  readonly packs?: readonly OfflinePack[];
  /**
   * The folder for `sync-streams.yaml` and `schema.ts`. Defaults to
   * `powersync`.
   */
  readonly out?: string;
  /**
   * The module `schema.ts` imports `column` and `Table` from. Defaults to
   * `@powersync/common`.
   */
  readonly import?: string;
  /**
   * App tables that sync with their parent subject, such as `job_parties` under
   * `jobs`. Each streams the rows whose `column` holds the id of a parent row
   * in the user's organizations (and, when the parent has `deleted-at`, one
   * that is not deleted). `table` is `schema.table`, `parent` is the type of a
   * table tagged `@bsb subject`, and the parent needs a tenant column. A child
   * needs an `id` column and a saved snapshot (`better-supabase gen
   * --save-snapshot`) for its column types.
   */
  readonly children?: readonly {
    readonly table: string;
    readonly parent: string;
    readonly column: string;
  }[];
}

/** Glue `better-supabase init` and `add` write for a framework or runtime. */
export type IntegrationName = (typeof INTEGRATION_NAMES)[number];

export interface EnvFileConfig {
  /** Env file `better-supabase dev env` writes. Defaults to `.env.local`. */
  readonly file?: string;
  /**
   * Prefix for the browser variables, such as `NEXT_PUBLIC_`; `'none'` for no
   * prefix. Detected from the framework by default.
   */
  readonly prefix?: string;
  /**
   * Extra variables `dev env` and `dev run` set, as `{ NAME: source }`. The
   * source is a variable the command already writes (`SUPABASE_URL`,
   * `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SECRET_KEY`, `SUPABASE_JWKS_URL`,
   * `SUPABASE_DB_URL`, `SUPABASE_JWT_SECRET`) or a key of `supabase status -o
   * json` such as `STUDIO_URL`. Use it when the app reads other names than the
   * ones the command writes, for example `SUPABASE_ANON_KEY`.
   */
  readonly map?: Readonly<Record<string, string>>;
}

/** An agent folder `better-supabase skills install` writes to. */
export type SkillsAgent = (typeof SKILLS_AGENTS)[number];

export interface SkillsConfig {
  /** Defaults to the agent folders the project has, else `agents`. */
  readonly agents?: readonly SkillsAgent[];
}

export interface KeysConfig {
  /**
   * Signing key file `better-supabase dev keys` writes. Defaults to
   * `supabase/signing_keys.json`.
   */
  readonly file?: string;
}

export interface DoctorConfig {
  /** Finding codes to skip, e.g. `['BS204']`. */
  readonly ignore?: readonly string[];
  /** Run only these checks, e.g. `['BS100', 'BS304']`. */
  readonly only?: readonly string[];
  /** Treat warnings as errors. */
  readonly strict?: boolean;
  /**
   * Report format: `text` (default), `sarif` (code scanning) or `github`
   * (workflow annotations). `--json` still wins.
   */
  readonly format?: "text" | "sarif" | "github";
  /** Write the report to this file. */
  readonly file?: string;
  /**
   * App source files doctor scans for API use (BS210). Globs relative to the
   * root. Defaults to `['src/**\/*.{ts,tsx}']`, plus
   * `<package>/src/**\/*.{ts,tsx}` for each package when the root is a pnpm,
   * npm, yarn or bun workspace.
   */
  readonly sources?: readonly string[];
  /**
   * A JSON file of accepted findings, `[{ code, target, reason }]`, relative to
   * the root. Doctor leaves out a finding the file lists, fails on an entry no
   * finding matches, and `doctor --update-baseline` rewrites it.
   */
  readonly baseline?: string;
  /**
   * How many policies a security definer helper may appear in before BS206 asks
   * for an inlinable `language sql stable` function. Defaults to 5.
   */
  readonly policyHelperLimit?: number;
  /**
   * Milliseconds the BS427 render probe may spend before it stops and reports a
   * BS252 finding with how many entries it checked. `0` lifts the limit, and
   * the cap of 400 trial renders with it. Defaults to 20000.
   */
  readonly probeBudgetMs?: number;
  /**
   * Policies per table and command. `max` is how many apply to one command of
   * one table before BS641 lists them with their origin. Defaults to 4.
   */
  readonly policies?: { readonly max?: number };
  /**
   * How many database reads one `Promise.all` may await before BS609 suggests a
   * read set. Defaults to 3.
   */
  readonly parallelReads?: number;
  /**
   * The app's own seal functions, as `schema.name`, such as
   * `['public.seal_secret_fields']`. BS352 skips a secret column that a
   * row-level `before` trigger running one of them assigns.
   */
  readonly sealTriggers?: readonly string[];
  /**
   * The BS405 limit in bytes. When the authorization provider's token hook has
   * a budget, it replaces that budget and the whole token keeps 2048. Otherwise
   * it limits the whole token's claims (default 2048).
   */
  readonly claimsLimit?: number;
  /** Which migrations the lock checks (BS229 to BS235) read. */
  readonly migrationSafety?: MigrationSafetyConfig;
}

export interface MigrationSafetyConfig {
  /**
   * The newest migration that is already applied everywhere, by file name
   * (`20260101000000_init.sql`) or version (`20260101000000`). Offline, doctor
   * checks only the migrations after it; with `--db-url` it checks the ones the
   * database hasn't applied. `init` and `add --adopt` set it to the latest
   * migration.
   */
  readonly since?: string;
}

/** One entity `gen api` serves, by `<instance>.<entity>`. */
export interface EntityApiEntityConfig {
  /** The block instance and entity key, such as `contracts.contract`. */
  readonly entity: string;
  /**
   * The operations to serve, from `list`, `get`, `create`, `update` and
   * `delete`. Default: every operation the entity's `api` declares.
   */
  readonly operations?: readonly (
    | "list"
    | "get"
    | "create"
    | "update"
    | "delete"
  )[];
  /**
   * The collection's path segment under `basePath`. Default: the entity's
   * plural.
   */
  readonly path?: string;
}

/** `gen.entityApi`: the entities `gen api` serves and where it writes. */
export interface EntityApiGen {
  readonly entities: readonly (string | EntityApiEntityConfig)[];
  /** The path the collections hang off. Default `/api`. */
  readonly basePath?: string;
  /**
   * The outputs to write, by emitter id: `next` (Next.js route handlers),
   * `openapi` and `mcp`. Default all three.
   */
  readonly emitters?: readonly string[];
  /**
   * The Next.js app directory. Default `src/app` (`app` without a `src`
   * folder).
   */
  readonly appDir?: string;
  /**
   * The module and export the routes get `route()` from. Default
   * `@/lib/supabase/server` and `bsb`.
   */
  readonly server?: { readonly module: string; readonly export: string };
  /**
   * The folder of the list queries, the OpenAPI module and the MCP tools,
   * relative to the project root. Default `api` next to the generated module.
   */
  readonly dir?: string;
  /** The OpenAPI document's `info`. Default the package name and `1.0.0`. */
  readonly info?: { readonly title: string; readonly version: string };
}

/** `gen.entityPages`: the page descriptors and where `gen` writes their output. */
export interface EntityPagesGen {
  readonly pages: readonly EntityPage[];
  /**
   * The Next.js app directory the list routes go under. Default `src/app`
   * (`app` when the project root has no `src` folder).
   */
  readonly appDir?: string;
  /**
   * The module and export the generated routes get `route()` from, as the app's
   * `server-core.ts` does. Default `@/lib/supabase/server-core` and `bsbCore`.
   */
  readonly server?: { readonly module: string; readonly export: string };
  /** The folder of the generated pgTAP files. Default `supabase/tests/scale`. */
  readonly scaleDir?: string;
}
