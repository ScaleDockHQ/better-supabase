# 1294: Define the import pipeline in one living record

- Status: accepted (living record)
- Date: 2026-12-06
- Summary: The import pipeline: record map, import mode, chunks, triggers and targets (living record)
- Absorbs: 0141, 0421, 0422, 0423, 0428, 0429, 0432, 0435, 0436, 0437, 0439,
  0441, 0599, 0612, 0613, 0667, 0669, 0671, 0844, 0856, 1217, 1223

## Context

The `imports` block moves an organization from a legacy system into
better-supabase: the same input twice writes nothing, a newer input changes
only what changed, a row a user edited afterwards is reported instead of
overwritten, and history comes in without firing the side effects of live
traffic. Its design was decided in 22 ADRs over four weeks, most of them
amending 0141 or each other. A reader who wanted the current rule for search
indexing during an import had to read 0141, 0421 and 0844 in order and know
that 0844 replaced part of 0421.

This record states the current design once. The absorbed ADRs stay readable
in `docs/decisions/archive/` under their numbers, because code comments and
docs cite them. The ledger below says what each number decided.

## Decision

### Record map and import mode

- `import_records` keeps one row per
  `(tenant_id, source, scope, entity, external_key, role)` with the subject
  it became, a content hash, the first and last run that saw it and
  `went_missing_at`. `role` lets one source record map to several subjects;
  `scope` separates administrations of one source and defaults to an empty
  string. A scope alias lets a cloned administration reuse another scope's
  subjects when the hash matches
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- `import_upsert_batch(run, entity, items)` is the single write path. An
  unknown key inserts, an equal hash is `unchanged` and writes nothing, a
  changed hash updates unless a user changed the row after the last import,
  which is `conflicted` and leaves the row alone. A dry run rolls back to a
  savepoint and returns counts only. A full run marks missing keys in
  `finish_import_run` and never deletes a row
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- A run has a `source`, `dry_run`, `full`, `input_checksum`,
  `correlation_id`, `scope_aliases`, `mapper_version`, timestamps and
  per-entity counts. Only one run per tenant and source is pending or
  running at a time
  ([0141](archive/0141-import-record-map-and-import-mode.md),
  [0439](archive/0439-import-mapper-version-and-record-hashes.md)).
- After a mapper fix, `reapply_import_records` clears the hash of records a
  run of another mapper version last wrote, so the next run rewrites them,
  and the conflict check still protects a user's edit.
  `export_import_hashes` returns the record map as one object per record.
  Both are service-role functions that run as their caller
  ([0439](archive/0439-import-mapper-version-and-record-hashes.md)).
- Import mode is a transaction-local run ID. `import_upsert_batch` begins
  the session itself and restores the caller's settings when the batch ends;
  `begin_import_session(run)` is service only and does the same for a
  transaction the caller controls. `import_run()` reports the run only to
  `service_role`, so a user session can never turn the mode on
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- In import mode the outbox follows `imports.events` (default: skip every
  event), row audit follows `imports.audit` (default `rows`, tagged
  `integration` with the run's correlation ID, or `summary`), a state
  machine accepts any declared status on insert with one `imported` history
  row, and `ctx.importing()` guards notifications, accounting auto-posting
  and stock taken by paid orders and shipped shipments. Explicit stock and
  ledger calls are not guarded, because an importer makes them on purpose
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- App SQL asks the same question with `better_supabase.importing()`, a
  stable security invoker function executable by the API roles. Block SQL
  keeps the inlined `ctx.importing()` expression
  ([0428](archive/0428-public-importing-function.md)).
- Drive sync writes the record map when the `imports` block is installed
  (`source = 'drive:<connection>'`, `entity = 'drive_node'`), skips a node
  whose hash is unchanged, and supports `sync.prune: 'mark'`. Without the
  block, `prune: 'mark'` is refused at render time
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- `createDataImporter` restores a data-lifecycle export through the record
  map with `source = 'restore'` and the `data_lifecycle_row` target. It
  rejects the lossy CSV export with `DATA_RESTORE_CSV`, and it overwrites a
  user's edit, because it rebuilds an organization instead of merging into a
  live one ([0141](archive/0141-import-record-map-and-import-mode.md)).

### Runs, batches and chunks

- `import_upsert_batch` reads the run without a row lock, so workers write
  batches of one run in parallel; only the counts update at its end locks
  the row. A cancel lands between batches
  ([0423](archive/0423-import-batches-do-not-lock-the-run.md)).
- `imports.run` adapts the batch size: it halves after a batch over
  `targetBatchMs` (default 30,000), doubles up to `maxBatchSize` after a
  batch under half of it, splits a batch that fails with `57014` in two, and
  returns `suggestedBatchSize`. Without `maxBatchSize` the size stays at 200
  ([0423](archive/0423-import-batches-do-not-lock-the-run.md)).
- A target may name a set-based `batch(run, items)` next to its one-row
  `write`. Classification stays per item; the items that need a write go to
  `batch` once, with `subjectId` on each, and the answer has one entry per
  item in order. When `batch` raises or answers the wrong length, each item
  falls back to `write` in its own subtransaction, and a repeated key
  flushes the collected items first. A parity test keeps both paths equal
  ([0436](archive/0436-import-targets-may-write-in-batches.md),
  [0844](archive/0844-index-search-once-per-import-run.md)).
- Classification of unchanged items stays a per-item loop: it costs 0.02 to
  0.09 ms per item, below the write path, so a set-based classify is not
  built ([0441](archive/0441-import-brief-items-verified-or-left-open.md),
  [0613](archive/0613-import-batches-report-conflicts.md)).
- A run finishes `completed_with_issues` only when some entity's
  `conflicted` count is above 0 or the run has errors. A batch returns the
  first 100 conflicting keys as `conflictKeys`, and
  `list_import_conflicts` pages all of them by `(created_at, id)`, up to
  1,000 a page ([0613](archive/0613-import-batches-report-conflicts.md),
  [1223](archive/1223-import-chunks-drop-their-items-when-done.md)).
- The inventory block contributes `stock_serial`, written by
  `import_stock_serial`. It moves no stock, because the level, its bin and
  lot buckets and the ledger follow movements only. An `out` or `scrapped`
  row is history and is written with its lot, without a location or bin. An
  `in_stock` row only checks a serial already in stock at that variant and
  location, in the bin and lot it names, and answers unchanged; anything else
  is `INVENTORY_SERIAL_NOT_IN_STOCK` or `INVENTORY_SERIAL_MOVED`. Taking an in-stock
  serial out is `INVENTORY_SERIAL_IN_STOCK`, a rename onto another row's number
  is `INVENTORY_SERIAL_TAKEN`, and a variant change is refused. It depends on
  `stock_count`, which puts serials in stock.
- `list_import_issues` and `list_import_diff` take `after` and return
  `next_cursor`. Issues page by `(created_at, id)` with a total capped at
  10,000; the diff pages by position in its jsonb array. The offset
  arguments still work while `after` is null
  ([0671](archive/0671-page-import-issues-and-diff-by-keyset.md)).
- The imports module owns `import_chunks`, one row per `(run, entity,
  chunk)`, closed to every API role, deleted with its run and with a tenant
  purge. `store_import_chunk`, `claim_import_chunk` (skip locked, with a
  lease), `complete_import_chunk`, `process_import_chunk` and
  `import_chunk_progress` are service-role functions; TypeScript exposes
  `imports.chunks`, `importChunkSchema`, `importChunkHandler` and
  `runImportWorker` ([0437](archive/0437-import-chunks-live-in-the-library.md)).
- A done chunk keeps its result and drops its items. `finish_import_run`
  raises `IMPORT_CHUNKS_OPEN` while a chunk is not done. A failure on the
  job's last attempt calls `fail_import_chunk(..., final => true)`, which
  fails the run with `IMPORT_CHUNK_FAILED`. The hourly
  `import_chunk_maintenance` job clears items of finished runs and of
  failures older than `chunks.keepFailedItems` (default `7 days`), and with
  `chunks.staleAfter` set it ends a run whose lease ran out and that showed no
  start, heartbeat or chunk activity for that long, with outcome `stale`, an
  `IMPORT_RUN_STALE` issue row and the side effects of a cancel
  (`chunks.onStale: "cancel"`, the default) or a failure with `import.failed`
  (`"fail"`). `process_import_chunk` skips a chunk of a run that is not
  running and, with the queue block, queues a chunk of a later wave again with
  a delay (`{ waiting: true }`) instead of failing the job, so waiting spends
  no attempt. `close_import_staging` sets `staging_closed_at`, after which
  `store_import_chunk` refuses with `IMPORT_STAGING_CLOSED`, and
  `chunks.requireClosedStaging` makes `finish_import_run` refuse with
  `IMPORT_STAGING_OPEN` until it ran. The run JSON reports
  `chunks: { pending, claimed, done, failed, bytes }`
  ([1223](archive/1223-import-chunks-drop-their-items-when-done.md)).
- A dry run through `import_upsert_batch` rolls each batch back, so a later
  entity cannot reach the rows of an earlier one: a built-in ref comes back
  missing and a key-map id points at no row. `process_import_dry_run(run)`
  writes every pending chunk of a dry run in one transaction, in wave order,
  each chunk in a savepoint, and rolls it back at the end. It sets
  `better_supabase.import_dry_run_hold` to the run, so `import_upsert_batch`
  skips its own rollback and bookkeeping, and records the key map, issues,
  counts and chunk results itself after the rollback. It is security invoker
  for the service role; `import_note_issue` and `import_note_warnings` gain a
  service-role grant for it. The per-batch dry run keeps its behavior.
- `options.clientHash: true` stores an item's `hash` (a string of 1 to 256
  characters) as the content hash instead of the hash of `data`. Off, `hash`
  is ignored.
- `options.pulls: "cursor"` adds `import_pulls`, one row per tenant, source
  and connection key (`''` for a source with one connection) with the cursor, a claim with a lease, the last success and error, a
  failure count and the next due time. Members with the manage permission
  read it through RLS, the audit module's row trigger covers it when
  `blockTables` is `all`, as it does the other import tables, and it is exported and erased with its tenant. The service-role
  functions `claim_import_pull`, `advance_import_pull` (stores a chunk and
  moves the cursor in one transaction), `complete_import_pull`,
  `fail_import_pull`, `delete_import_pull`, `due_import_pulls` and
  `import_hashes` (the stored hash of up to 1,000 keys) come with it. Each
  takes a trailing `key`; `advance` and `complete` take a `run` of the same
  tenant and source, so an app that stages chunks itself records the run.
  A failure, a recovery and a removal each write one audit entry when the audit
  module is installed; a cursor, lease or timestamp change writes none. A claim whose lease ran out is taken over
  by the next claim, so no housekeeping job is needed.
- `options.mappingProfiles: true` adds `import_mappings`, one row per tenant
  and source with the mapping a user confirmed and a `version` that rises on
  each save. `get_import_mapping`, `save_import_mapping` and
  `delete_import_mapping` check `imports.manage` for the named tenant before
  any lookup, so a caller without it gets `IMPORT_FORBIDDEN` for a stored and
  a missing mapping alike. A save or delete at another version is
  `IMPORT_MAPPING_CHANGED` (409). Each one records `import_mapping.*` with a
  `configuration` audit entry, the audit module's row trigger covers the table
  when `blockTables` is `all`, and the rows go with a tenant export and purge.

### Triggers during an import: audit, search, document freeze, numbering

- Every row audit trigger the library writes carries
  `when (import_run() is null or import_audit is distinct from 'summary')`,
  so a summary import starts no audit function per row. The check also
  stays inside the function for older triggers
  ([0422](archive/0422-audit-trigger-import-check-in-when.md)).
- The three `audit(statement => true)` triggers carry the same `when`
  clause, so a summary import builds no transition tables
  ([0612](archive/0612-statement-audit-skips-import-summaries.md)).
- The deferred row trigger stays the audit default for import targets, and
  `audit.statement` stays opt-in: measured on 3,000 inserts, the statement
  trigger cost 0.33 ms per row against 0.24 ms for the row trigger. A batch
  that needs less audit cost uses `imports.audit: summary`
  ([0435](archive/0435-audit-statement-is-not-the-import-default.md)).
- With the search module installed, `import_upsert_batch` sets
  `better_supabase.search_deferred`. `search_enqueue` then notes each key in
  `import_search_dirty (run_id, subject_type, subject_id)`, and
  `finish_import_run` and `cancel_import_run` call `search_refresh_run`,
  which indexes each record once per run. A record written by a running
  import is searchable only once the run closes. Code that sets the flag
  without a run still notes keys in transaction-local settings for
  `search_refresh_dirty`
  ([0421](archive/0421-search-defers-indexing-during-imports.md),
  [0844](archive/0844-index-search-once-per-import-run.md)).
- `search_refresh` rewrites a document only when its tenant, title, body,
  URL or description changed. Watch triggers are static statements, and
  `watch[].columns` limits the update trigger to named columns
  ([0421](archive/0421-search-defers-indexing-during-imports.md)).
- `recordTypes.<type>.search.statement: true` replaces the row index
  trigger with three statement triggers on `search_index_stmt`, which pass
  the transition table ids to `search_enqueue_many`. Row triggers stay the
  default ([0844](archive/0844-index-search-once-per-import-run.md)).
- `bsb_document_freeze` checks import mode in its `when` clause, so the
  deferred event is never queued during an import; the function cannot
  check it, because it runs at commit after the batch has restored the flag
  ([0599](archive/0599-document-freeze-import-when.md)).
- A quote or invoice whose number is taken fails by default. With
  `data.onTaken: 'next_free'` the import issues the next free number and
  warns `IMPORT_NUMBER_REASSIGNED`; any other value is
  `IMPORT_ITEM_INVALID`
  ([0432](archive/0432-imports-reissue-a-taken-number-on-request.md)).
  `set_fixed_number(entity, number, 'next_free')` does the same for an
  entity that counts its own numbers without a numbering sequence (work
  items, cases, deals and the rest of `assignNumberSql`'s callers): a taken
  number falls back to the next one, the replaced number goes to
  `better_supabase.number_reassigned`, and `import_apply_batch` turns it into
  the item warning. An entity with a numbering sequence and orders still
  fail, because a sequence number may repeat across periods.
- `list_import_source_runs` checks the permission that lists a tenant's
  runs, like `list_import_runs`.
- The functions that load a run by id (`get_import_run`, `cancel_import_run`,
  `list_import_issues`, `list_import_conflicts`, `list_import_diff`) share one
  `recordGuard`: outside the run's organization the answer is
  `IMPORT_NOT_FOUND`, as for a missing run; a member without `imports.manage`
  gets `IMPORT_FORBIDDEN`.
- The batch resolves `refs` with the item's scope and the primary role, as
  `import_resolve` does: the record of the item's own scope first, then of a
  scope the run's `scopeAliases` allows. It matched any scope and role before,
  so a key that exists in two scopes linked to either.
- The `open_item` target builds its one balance line itself, so
  `invoices.options.openItemLine` (`{ description?, fields? }`, the shape of
  `depositLine`) sets the line's description and the columns the app adds to
  the line table. It is the only import target that builds its own line;
  `invoice`, `quote` and `order` items carry their lines.
- A write result with `unchanged: true` on its primary subject counts the item
  as unchanged; the import record still takes the new hash and run and loses
  its went-missing mark. A changed `accounting_entry` item whose entry is
  posted uses it: the entry stays as it is, with the warning
  `IMPORT_ENTRY_POSTED`. A draft entry is still replaced.
- The batch target's "one result per item" refusal carries the hint
  `IMPORT_ITEM_INVALID`, like the other item errors.

### Import targets and built-in entities

- A block contributes a target through the `importTarget` contribution in
  `sql/contributions.ts`, and app tables get a generic one from their config
  ([0141](archive/0141-import-record-map-and-import-mode.md)).
- A block manifest declares the same entities as
  `importTarget: [entity, ...]`. `importTargetsOf(blocks)` from
  `better-supabase/blocks/imports` lists them and fails when two blocks
  declare one entity. `tests/blocks/imports/targets.test.ts` keeps the
  manifests equal to the SQL contributions. Fourteen blocks declare targets
  today ([0856](archive/0856-declare-an-import-target-in-the-manifest.md)).
- `party`, `product`, `stock_allocation` and `stock_count` have a `batch`
  function that writes provably plain new items in one statement per table
  and passes every other item to the one-row write. A built-in entity gets
  `batch` only when it is at least 20 percent faster than the one-row path;
  `supplier_item` and `asset` do not qualify. The batch functions use
  scalar subqueries on indexed keys, turn `enable_nestloop` off, and run as
  security invoker with `import_upsert_batch` as their only caller
  ([1217](archive/1217-built-in-import-entities-write-in-batches.md)).
- The inventory block contributes `stock_allocation`, written by
  `import_stock_allocation`. The row is stored as given; an open allocation
  adds to the location's `reserved` stock, and no stock movement or event is
  written. A later run replaces an open allocation and keeps a fulfilled or
  released one with `IMPORT_DOCUMENT_CHANGED`
  ([0669](archive/0669-import-stock-allocations.md)).
- `stock_count` takes a location by id or code and lines by variant id or
  sku, and writes a count with no location to the tenant's only active
  location ([0441](archive/0441-import-brief-items-verified-or-left-open.md),
  [1223](archive/1223-import-chunks-drop-their-items-when-done.md)).

- `inventory.options.defaultCountLocation: { code, name }` gives the
  `stock_count` target a location when the organization has no active one: it
  creates it or reactivates the archived one with that code. Inventory's own
  locations table only. `onUnknown` and `onAmbiguous` (`"error"` or
  `"default"`, both `"error"` by default) also send a count with an unknown
  location, or without one among several active ones, there, each with the
  item warning `IMPORT_COUNT_LOCATION_DEFAULTED` carrying the name it gave.
  They are two flags rather than one `when` list because each answers a
  different source defect and is turned on alone.

### Historical data

- Quote, invoice, opening-balance and order imports take their default
  titles from `quotes.titleTemplate`, `invoices.titleTemplate`,
  `invoices.openingTitleTemplate` and `orders.titleTemplate`, each with a
  `{number}` placeholder. A title in the item still wins
  ([0429](archive/0429-import-titles-follow-a-template-option.md)).
- A stored quote is kept as imported. With `data.update: 'apply'` and a
  changed line count, `import_quote` reopens the quote to draft, replaces
  the lines through `set_quote_lines`, then restores the status, dates and
  answer, and applies the stored `taxLines` and `totals` with the same
  mismatch warnings as a first import. An app table that guards the quote
  status with its own trigger skips it with `better_supabase.importing()`
  ([0667](archive/0667-historical-quote-import-over-a-decided-quote.md)).

### Rule for new work

A new import target, built-in entity or import-mode guard follows this
record, and the change edits the matching subsection here in the same pull
request. A change that reverses a point above is a new ADR that supersedes
that point, and this record then links the new ADR in place of the old
statement.

## Ledger

| ADR                                                                  | Decision                                                                                                                                                            |
| -------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [0141](archive/0141-import-record-map-and-import-mode.md)            | Introduced the record map, `import_upsert_batch`, the reshaped runs, import mode, drive sync on the record map and the data-lifecycle restore.                      |
| [0421](archive/0421-search-defers-indexing-during-imports.md)        | Deferred search indexing to once per batch, made `search_refresh` skip unchanged documents and made watch triggers static; its per-batch flush is replaced by 0844. |
| [0422](archive/0422-audit-trigger-import-check-in-when.md)           | Moved the summary-mode check of row audit triggers into their `when` clause.                                                                                        |
| [0423](archive/0423-import-batches-do-not-lock-the-run.md)           | Dropped the run lock from `import_upsert_batch` and made `imports.run` adapt and split its batch size.                                                              |
| [0428](archive/0428-public-importing-function.md)                    | Added `better_supabase.importing()` for app SQL.                                                                                                                    |
| [0429](archive/0429-import-titles-follow-a-template-option.md)       | Made default import titles come from per-module `titleTemplate` options.                                                                                            |
| [0432](archive/0432-imports-reissue-a-taken-number-on-request.md)    | Added `onTaken: 'next_free'` for quote and invoice imports and tested dry-run cancel and back-to-back runs.                                                         |
| [0435](archive/0435-audit-statement-is-not-the-import-default.md)    | Kept the deferred row audit trigger as the default for import targets after measuring the statement trigger slower.                                                 |
| [0436](archive/0436-import-targets-may-write-in-batches.md)          | Let a target name a set-based `batch` function with a per-item fallback and a parity test.                                                                          |
| [0437](archive/0437-import-chunks-live-in-the-library.md)            | Moved import chunks into the library with claim, process and worker functions.                                                                                      |
| [0439](archive/0439-import-mapper-version-and-record-hashes.md)      | Recorded a run's mapper version and added `reapply_import_records` and `export_import_hashes`.                                                                      |
| [0441](archive/0441-import-brief-items-verified-or-left-open.md)     | Recorded which import brief items were already shipped, measured away or still open.                                                                                |
| [0599](archive/0599-document-freeze-import-when.md)                  | Moved the import check of `bsb_document_freeze` into its `when` clause.                                                                                             |
| [0612](archive/0612-statement-audit-skips-import-summaries.md)       | Gave the statement audit triggers the same summary-mode `when` clause as the row trigger.                                                                           |
| [0613](archive/0613-import-batches-report-conflicts.md)              | Finished runs on the `conflicted` count instead of a text match and returned `conflictKeys` from a batch.                                                           |
| [0667](archive/0667-historical-quote-import-over-a-decided-quote.md) | Let `update: 'apply'` replace the lines of a sent or decided quote and restore its status.                                                                          |
| [0669](archive/0669-import-stock-allocations.md)                     | Added the `stock_allocation` import target to the inventory block.                                                                                                  |
| [0671](archive/0671-page-import-issues-and-diff-by-keyset.md)        | Paged the import issue and diff lists by keyset with a capped total.                                                                                                |
| [0844](archive/0844-index-search-once-per-import-run.md)             | Indexed search once per run through a notes table and added statement search triggers and `subjectId` for batch targets.                                            |
| [0856](archive/0856-declare-an-import-target-in-the-manifest.md)     | Declared import targets in block manifests with `importTargetsOf` and a test that keeps them equal to the SQL.                                                      |
| [1217](archive/1217-built-in-import-entities-write-in-batches.md)    | Gave four built-in entities a `batch` function under a 20 percent rule.                                                                                             |
| [1223](archive/1223-import-chunks-drop-their-items-when-done.md)     | Made done chunks drop their items, refused finishing runs with open chunks and added chunk maintenance and conflict paging.                                         |

## Open items

- Brief item 1.22 from 0441, an ordered-series import warning and a chunk
  sort, is not built: neither the imports module nor the chunk functions
  order or check a series.
- 0421 asked doctor to report a watched search table that gets no watch
  trigger (one created after the module files that is neither an app table
  nor a block table). No doctor check does this yet.
- The medium and later brief items 0441 lists as not started cannot be
  checked from this repository, because the brief lives outside it. Each
  gets its own ADR or an edit here when its slice lands.

The other items 0441 left open have shipped since: localized seeds (6.2,
`SEED_LOCALES` in `sql/seed-labels.ts`), not-null inferred from function
bodies (8.2, `inferNotNull` in `cli/gen`), the `sanitizeText` packs (4.6,
`TEXT_PACKS` in `better-supabase/normalize`), `indexes.skip` (9.4) and the
compact permission snapshot (9.5, ADR 0524).

## Alternatives considered

- Keep the 22 ADRs as they were: each later one amends an earlier one, so
  the current rule exists only as the sum of a chain.
- Rewrite 0141 in place: it would erase the dated record that other ADRs,
  comments and docs cite under each number.

## Consequences

One page now states the import design, and the archived ADRs keep their
history and numbers for existing citations. Every change to the import
pipeline has to keep this record current, which a reviewer checks with the
rule above. Revisit the record's shape if it grows past what one page can
hold, by splitting a subsection into its own living record.
