import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** What an import run does with one outbox event type (ADR 0141). */
export type ImportEventMode = "skip" | "tag" | "emit";

/** `blocks['imports'].options`. */
export type ImportsSqlOptions = {
  readonly targets?: unknown;
  /**
   * How a bare target (`targets: ["invoice"]` or `invoice: true`) finds its
   * functions: `write` and `updatedAt` are templates with `{entity}` in
   * `schema` (default `public`, `import_{entity}`,
   * `import_{entity}_updated_at`).
   */
  readonly targetConvention?: {
    readonly schema?: string;
    readonly write?: string;
    readonly updatedAt?: string;
  };
  /**
   * Event type (or `default`) to `skip`, `tag` (emit with `importRunId` in the
   * payload) or `emit`. An unlisted type is skipped.
   */
  readonly events?: Readonly<Record<string, ImportEventMode>>;
  /** `rows` audits every row change; `summary` one entry per entity and run. */
  readonly audit?: "rows" | "summary";
  /**
   * How long stored chunks keep their items, as intervals such as `"7 days"`. A
   * done chunk drops them at once; a failed one after `keepFailedItems`
   * (default 7 days). With `staleAfter` set, `maintenance()` ends a pending or
   * running run whose lease ran out and that showed no sign of life (start,
   * heartbeat or chunk activity) for that long: `onStale` `"cancel"` (the
   * default) cancels it as `cancel_import_run` does, `"fail"` fails it and
   * records `import.failed`. Either way the run's outcome is `stale` and it
   * gets an `IMPORT_RUN_STALE` issue row (ADR 1223). `requireClosedStaging:
   * true` makes `finish_import_run` refuse with `IMPORT_STAGING_OPEN` until
   * `close_import_staging` ran for the run.
   */
  readonly chunks?: {
    readonly keepFailedItems?: string;
    readonly staleAfter?: string;
    readonly onStale?: "cancel" | "fail";
    readonly requireClosedStaging?: boolean;
  };
  /**
   * `true` stores an item's own `hash` (a string up to 256 characters) as its
   * content hash instead of hashing `data`, so a source that already hashes its
   * rows skips the unchanged ones and `importHashes` answers with its values.
   * An item without `hash` is hashed as before. The stored hashes were the
   * server's until then, so the first run that sends `hash` counts every hashed
   * item as updated once. Default `false`.
   */
  readonly clientHash?: boolean;
  /**
   * `"cursor"` adds `import_pulls`: one row per tenant and API source with its
   * cursor, claim, last success, last error and next due time, and
   * `claim_import_pull`, `advance_import_pull` (stores a chunk and moves the
   * cursor in one transaction), `complete_import_pull`, `fail_import_pull`,
   * `due_import_pulls` and `import_hashes`. Unset adds nothing.
   */
  readonly pulls?: "cursor";
  /**
   * `true` adds `import_mappings`: one row per tenant and source with the
   * mapping a user confirmed and an optimistic `version`, read and written by
   * members with `imports.manage` through `get_import_mapping`,
   * `save_import_mapping` and `delete_import_mapping`. Default `false`.
   */
  readonly mappingProfiles?: boolean;
  /**
   * `true` records what each run writes, so `revert_import_run` can undo it:
   * `import_changes` keeps the old values of the columns a run changed, which
   * can be personal data, until `keepFor` after the run ended (default `"30
   * days"`). Every write reads its row twice more. Default `false`.
   */
  readonly revert?: boolean | { readonly keepFor: string };
};

export const importsSqlOptions: BlockOptionsSchema<ImportsSqlOptions> =
  blockOptions<ImportsSqlOptions>({
    targets: option.unknown(),
    targetConvention: option.unknown<{
      readonly schema?: string;
      readonly write?: string;
      readonly updatedAt?: string;
    }>(),
    events: option.unknown<Readonly<Record<string, ImportEventMode>>>(),
    audit: option.string<"rows" | "summary">(),
    chunks: option.unknown<{
      readonly keepFailedItems?: string;
      readonly staleAfter?: string;
      readonly onStale?: "cancel" | "fail";
      readonly requireClosedStaging?: boolean;
    }>(),
    clientHash: option.boolean(),
    pulls: option.string<"cursor">(),
    mappingProfiles: option.boolean(),
    revert: option.unknown<boolean | { readonly keepFor: string }>(),
  });
