import type { BlockCategory, PartDefaults } from "../blocks/define-block.ts";
import type { EntityApi } from "../blocks/entity-surface.ts";
import type { PortName } from "../blocks/ports.ts";
import type {
  BlockEnvKey,
  BlockProvider,
  BlockWorker,
} from "../blocks/wiring.ts";
import type { ActionDescriptor, BlockSchedule } from "../core/automation.ts";
import type { FieldSpec } from "../core/table-json-schema.ts";
import type { BlockSqlEntitySpec, BlockSqlTableSpec } from "../sql/context.ts";
import type { BlockSqlLink } from "../sql/links.ts";
import type { BlockSqlRead } from "../sql/reads.ts";
import type { PresetAccess, PresetScope, PresetTenantName } from "./fields.ts";

/** One SQL module in the preset catalog: a key of `blocks` in the config. */
export interface PresetCatalogBlock {
  readonly name: string;
  readonly title: string;
  readonly category: BlockCategory;
  /** The modules it needs with the default options. */
  readonly requires: readonly string[];
  /** What it needs instead under an access model, where that differs. */
  readonly requiresByAccess?: Partial<
    Readonly<Record<PresetAccess, readonly string[]>>
  >;
  /** The scopes it runs in; unset, every scope. */
  readonly scopes?: readonly PresetScope[];
  /** Tenant names that would rename a table or column to a name it already uses. */
  readonly tenantNameClashes?: readonly PresetTenantName[];
  /**
   * The nouns `blocks.<name>.names` renames, with what config resolution needs
   * to name them and register their subjects.
   */
  readonly entities?: PresetCatalogEntities;
  /** Modules it works with when installed; `*` is every module. */
  readonly integrates: readonly string[];
  /** The manifest that installs it, a key of `manifests`. */
  readonly manifest: string;
  /** The generic blocks it adds contributions to (`BlockSql.contributes`). */
  readonly contributes?: readonly string[];
  /** The links it declares to other blocks' entities (ADR 0196). */
  readonly links?: readonly BlockSqlLink[];
  /** The composed reads the block ships (ADR 0196). */
  readonly reads?: readonly BlockSqlRead[];
  /**
   * The declared defaults the block seeds, with the variants it offers (ADR
   * 0196).
   */
  readonly seeds?: { readonly variants: readonly string[] };
}

/** An automation a block ships as a default `automation_defaults` row. */
export interface PresetCatalogAutomation {
  readonly key: string;
  readonly name: string;
  /** The event type that starts it, with the default names. */
  readonly trigger: string;
  readonly subjectType: string;
  /** The action kinds it runs. */
  readonly actions: readonly string[];
  /** False when it ships turned off. */
  readonly enabled: boolean;
  readonly requires: readonly string[];
}

/** A block's entities as the catalog carries them. */
export interface PresetCatalogEntities {
  readonly specs: Readonly<Record<string, BlockSqlEntitySpec>>;
  /** The tables that hold them, with their default names and columns. */
  readonly tables: Readonly<
    Record<string, Pick<BlockSqlTableSpec, "name" | "columns">>
  >;
  /** The default permission key of each module action. */
  readonly keys: Readonly<Record<string, string>>;
}

/** One block manifest (ADR 0029): what `lib/blocks.ts` wires. */
export interface PresetCatalogManifest {
  readonly name: string;
  /** The SQL modules it installs. */
  readonly sql: readonly string[];
  readonly category: BlockCategory;
  /** Its export and subpath, when it has a TypeScript client. */
  readonly client: { readonly export: string; readonly subpath: string } | null;
  readonly consumes: Partial<
    Readonly<Record<PortName, "optional" | "required">>
  >;
  readonly provides: readonly PortName[];
  /** The export of its subpath that builds its repository extension. */
  readonly extension?: string;
  /**
   * The types its subpath exports that carry one of its entities' names, which
   * `gen` aliases under the renamed names.
   */
  readonly entityTypes?: readonly PresetCatalogEntityType[];
  /**
   * JSON Schemas of the inputs its client takes, by entity key, from the
   * Standard Schemas the block exports.
   */
  readonly entitySchemas?: Readonly<Record<string, PresetCatalogEntitySchemas>>;
  /**
   * The permission keys its entities declare, by entity key and verb
   * (`entities.<key>.permissions`), for `gen`'s permission catalog.
   */
  readonly entityPermissions?: Readonly<
    Record<string, Readonly<Record<string, string>>>
  >;
  /**
   * The list surface of each entity that declares one (`entities.<key>`'s
   * `sorts`, `facets`, `filters` and `search`), for the entity page generator
   * (ADR 0859).
   */
  readonly entityLists?: Readonly<
    Record<
      string,
      {
        readonly sorts?: readonly string[];
        readonly facets?: readonly string[];
        readonly filters?: readonly string[];
        readonly search?: boolean | readonly string[];
      }
    >
  >;
  /**
   * How `gen api` calls each entity that declares it (`entities.<key>.api`, ADR
   * 1333).
   */
  readonly entityApis?: Readonly<Record<string, EntityApi>>;
  /**
   * The block's events: the event map type its subpath exports and the event
   * types, in its default names.
   */
  readonly events?: {
    readonly type: string;
    readonly types: readonly string[];
  };
  /**
   * The write names of its record binding (`block.record`), present when the
   * block binds to records; `gen` puts the block on each served record type.
   */
  readonly record?: readonly string[];
  /** The env keys it reads, for `.env.example` and doctor's BS504. */
  readonly env?: readonly BlockEnvKey[];
  /** The interfaces the app implements for it, for `providers.ts` and BS505. */
  readonly providers?: readonly BlockProvider[];
  /** The registry items that hold its routes, without the framework suffix. */
  readonly routes?: readonly string[];
  /** The crons or processes it needs. */
  readonly workers?: readonly BlockWorker[];
  /** The action kinds it ships, for the action registry. */
  readonly actions?: readonly ActionDescriptor[];
  /** The timers it runs on the queue's `block_ticks`. */
  readonly schedules?: readonly BlockSchedule[];
  /** The automations it ships as default rows. */
  readonly automations?: readonly PresetCatalogAutomation[];
  /** The blocks it is built from (a composite, ADR 0196). */
  readonly composes?: readonly string[];
  /** What a composite sets on each part until the app does. */
  readonly defaults?: Readonly<Record<string, PartDefaults>>;
  /** The composites that list it as a part. */
  readonly composedBy?: readonly string[];
}

/** One entity's input schemas, in the block's default names. */
export interface PresetCatalogEntitySchemas {
  readonly input?: PresetCatalogInputSchema;
  readonly change?: PresetCatalogInputSchema;
  readonly listFilter?: PresetCatalogInputSchema;
  readonly output?: PresetCatalogInputSchema;
}

/** One input schema: its fields as `entitySchema` takes them, and JSON Schema. */
export interface PresetCatalogInputSchema {
  readonly title: string;
  readonly fields: Readonly<Record<string, FieldSpec>>;
  readonly jsonSchema: Readonly<Record<string, unknown>>;
  /** The name the block's subpath exports the schema under. */
  readonly export?: string;
}

/** A block type named after one of its entities, such as `Task`. */
export interface PresetCatalogEntityType {
  readonly name: string;
  /** Takes the extra columns as its first type parameter, `F`. */
  readonly fields?: true;
}

/**
 * One item of the `@better-supabase` shadcn registry: glue the app copies (`npx
 * shadcn add @better-supabase/<name>`), for some blocks, frameworks and
 * platforms.
 */
export interface PresetGlueItem {
  readonly name: string;
  readonly title: string;
  /** The SQL modules the item needs. */
  readonly blocks: readonly string[];
  readonly frameworks: readonly string[];
  readonly platforms: readonly ("web" | "native")[];
  /** Where its files go, as shadcn targets (`@lib/blocks.ts`, `~/app/...`). */
  readonly targets: readonly string[];
  /** The env keys its files read. */
  readonly envVars?: readonly string[];
  /** The named preset a bundle item (`registry:item`) installs the glue of. */
  readonly preset?: string;
}

/** What `scripts/build-catalog.ts` writes to `catalog.generated.ts`. */
export interface PresetCatalog {
  readonly blocks: readonly PresetCatalogBlock[];
  readonly manifests: readonly PresetCatalogManifest[];
  readonly glue: readonly PresetGlueItem[];
}

/**
 * Derived table-mapping support for a block, computed from
 * `names.tables[*].app` (D3).
 */
export interface BlockCatalogMapping {
  readonly level: "full" | "partial" | "none";
  readonly tables: readonly string[];
}

/** One block in the public catalog: what the docs, the site and Create list. */
export interface BlockCatalogEntry {
  readonly name: string;
  readonly title: string;
  /** The heading it is listed under, one of `BlockCatalog.categories`. */
  readonly category: string;
  readonly description: string;
  readonly requires: readonly string[];
  readonly integrates: readonly string[];
  readonly modes: readonly string[];
  /** Outbox event types the module emits when the outbox is installed. */
  readonly events: readonly string[];
  /** The `better-supabase/blocks/<name>` subpath, when it has a client. */
  readonly subpath: string | null;
  /** The registry item with its React hooks and the source file. */
  readonly react: { readonly item: string; readonly source: string } | null;
  /** The docs page that covers the module. */
  readonly docs: string;
  /** Whether the block's tables can be mapped onto application tables (D3). */
  readonly mapping: BlockCatalogMapping;
}

export interface BlockCatalogPreset {
  readonly name: string;
  readonly title: string;
  readonly description: string;
  readonly group: string;
  readonly groupTitle: string;
  readonly blocks: readonly string[];
}

/** What `scripts/build-catalog.ts` writes to `BLOCK_CATALOG`. */
export interface BlockCatalog {
  readonly categories: readonly string[];
  readonly blocks: readonly BlockCatalogEntry[];
  readonly presets: readonly BlockCatalogPreset[];
}
