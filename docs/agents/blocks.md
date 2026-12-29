# Blocks

A block is one or more SQL modules plus, optionally, a TypeScript side under
`better-supabase/blocks/<name>`. Read `database.md` first for the fixture
workflow; this page is the checklist for a new block.

## Naming

Every block follows one convention (ADR 0130). The docs page
`concepts/naming.mdx` carries the same list; change both together. Names
that break it today move in one breaking minor with rename maps and a
codemod; a new block uses the convention from the start.

1. Block names are kebab-case. Existing block names do not change.
2. An entity key equals its `singular`. Entity keys are unique across all
   blocks. When the noun is generic (`document`, `request`, `entry`,
   `policy`, `task`, `type`, `location`, `key`, `link`, `view`, `field`,
   `node`, `server`, `snapshot`, `definition`, `project`) or another block
   uses it, prefix it with the block noun: `knowledge_document`,
   `leave_request`, `drive_node`. The block that owns the plain noun keeps
   it (`documents` keeps `document`, `tasks` keeps `task` and `project`).
3. A table is the plural of its entity in snake_case (`compliance_policy`
   becomes `compliance_policies`). A table that is not an entity (a link,
   log or history table) starts with its entity's singular:
   `task_assignees`, `case_actions`. Uncountable nouns stay singular:
   `control_evidence`, `webhook_inbox`, `subject_user_state`,
   `chat_state_cache`, `scim_sync_log`, `ai_message_feedback`,
   `ai_model_catalog`, `attachment_cleanup`, `custom_emoji`. Acronym
   prefixes of a standard stay (`ssf_*`, `scim_*`, `oauth_*`).
4. `subject` is the SQL term and `record` is the docs term. The columns
   `subject_type` and `subject_id`, the `subjects` module and the
   `subject.*` events keep their names.
5. A permission key is `<area>.<verb>`. The area is the block name in
   snake_case. Exceptions: `messaging`, `comments` and `channels` share
   `messages.*` because they share one table (`channels` keeps `channels.*`
   for channel settings); `organizations` owns `organization.*`,
   `members.*` and `platform.*`; `platform.*` stays for platform-wide
   actions.
6. Permission verbs: `read` (see), `write` (create and change records),
   `delete` (only when deleting differs from writing), `manage` (configure
   the block, act on everyone's records), plus domain verbs (`approve`,
   `submit`, `review`, `acknowledge`, `collect`, `assign`, `grant`,
   `assess`, `close`, `invite`, `record`). Never `view`, `edit` or `admin`.
   A key never has three parts: `custom_fields.sensitive.read` becomes
   `custom_fields.read_sensitive`.
7. An event type is `<entity singular>.<past tense verb>`, where the entity
   is the one that changed, whichever block wrote it. Lifecycle verbs:
   `created`, `updated`, `deleted`, `archived`, `restored`, `purged`. Never
   `saved` (emit `created` or `updated`), `removed` (emit `deleted`),
   `upserted`, `edited` (emit `updated`), `canceled` (write `cancelled`) or
   `<attribute>_set` (emit `<attribute>_changed`). A child record may use
   `<child>_added` and `<child>_removed` on its parent. The verbs that end a
   record mean `cancelled` (stopped before it took effect), `voided` (an
   issued document made invalid), `closed` (finished, reopenable),
   `withdrawn` (taken back by the submitter), `revoked` (taken back by the
   grantor) and `rejected` (refused by a reviewer). `check:naming` rejects the synonyms
   `aborted`, `abandoned`, `dismissed`, `discarded`, `deactivated`,
   `invalidated`, `finished`, `stopped` and `terminated`, except the two types
   in `eventVerbs.endingExceptions`. Payload keys are
   camelCase and carry `organizationId` when the event has a tenant.
8. A hint code is `<ENTITY>_<REASON>` in upper snake case, from the entity
   singular: `CONTROL_FORBIDDEN`, `TASK_NOT_FOUND`. The prefix is a run of the
   block's name words (`AI_EVAL_` for `ai-evals`) or an entity noun listed in
   `hints.allowlist` of `api/naming.json`; `ACTOR_`, `CREDENTIAL_`,
   `IMPORT_ITEM_` and `NUMBER_` come from shared cores. A block has one key:
   its manifest name is also its SQL module name (`tests/blocks/composition.test.ts`
   lists the second modules a block installs).
9. SQL functions are named through `ctx.fn`, from the entity singular:
   `create_<entity>`, `update_<entity>`, `get_<entity>`, `list_<entities>`,
   `delete_<entity>`, plus domain verbs (`close_case`, `assess_risk`).
   Hooks are `before_<entity>_<action>` and `after_<entity>_<action>`.
10. Exports: `create<Pascal>`, `<camel>Block`, `<camel>Events`. Acronyms are
    written as words: `createOauthServer`.
11. Docs: the page title is the block's plain name in title case, optionally
    with a short qualifier ("Audits and inspections", "Usage and quotas");
    never a pre-0.15 name. The first sentence names the block by its block
    name. The URL is `/docs/blocks/<block-name>`.
12. Manifest `category` decides the docs folder through `BLOCK_GROUPS` in
    `scripts/docs-drift.ts`.

## The SQL module

- One file in `src/sql/modules/<name>.ts` exporting a `BlockSqlDefinition`
  with `NAMES` (logical tables, columns, options and hooks), `contract` (the
  functions the TypeScript side calls) and `build(ctx)`. Append it to
  `SQL_MODULES` in `src/sql/registry.ts`: the position is part of the file
  name, so new modules always go at the end. A module whose table the
  subject checks of `comments` or `attachments` name sets `before:
  "comments"`: it renders ahead of them and its file takes the number before
  theirs, so it still goes at the end (ADR 0025).
- Functions live in `ctx.schema` (`better_supabase` by default), tables use
  `create table if not exists`, and no line of a schema file starts with
  `insert`, `select` or another data statement (`tests/sql/registry.test.ts`).
  Rows go in `data(ctx)` instead.
- A module that stores rows per subject (a `subject_type` and `subject_id`)
  renders `subjectMergeHandler` with `moveSubjectRows` from
  `src/sql/subject-merge-sql.ts`, so record merges move its rows (ADR 0072).
  A block that merges its own records renders `recordMergeFunction`.
- A function that signs, confirms, reviews, approves, pays, posts or refunds in
  a person's name gets the line `-- @bsb-human-only` directly above its
  `create or replace function` (plpgsql only). The generator adds the check that
  refuses agents, OAuth clients and support sessions. Otherwise add the name to
  `OPEN_TO_AGENTS` in `tests/sql/actor-write-guard.test.ts` and its reason to
  ADR 1395.
- Permissions go through the scope port, never the access contract by name:
  `ctx.scope.can(id, key)` in functions, `ctx.scope.check(column, key)` in
  policies, `ctx.scope.ids(key)` for the set of scope ids, `ctx.scope.canUser`,
  `ctx.scope.platform`, `ctx.scope.members()`, and `ctx.scope.guest(tenant,
  type, id, action)` or `ctx.scope.guestParty(tenant, type, id)` to let guests
  in, or-ed onto the member check with `guestOr` (`false` without guests, ADR
  0070). In `tenant` scope they render
  the access contract (`can`, `tenant_ids_with`, `is_platform`);
  `tests/sql/scope.test.ts` fails on a literal call in `src/sql/modules`. A
  module that needs tenants declares `scopes: ["tenant"]`. One that runs per
  user or in one shared space uses `ctx.scope.column()` for its scope column,
  `ctx.scope.bind` or `ctx.scope.value` for scope id arguments, and
  `ctx.scope.eq` to compare scope ids, and gets golden files under
  `tests/sql/__golden__/scope-*`.
- Name module functions, triggers, indexes and policies through `ctx.fn`,
  `ctx.trigger` or `ctx.naming.rename(...)`, never a literal that contains
  `organization` or one of the module's entity nouns, so
  `blocks.memberships.names.organization` and `blocks.<name>.names` rename
  them (`tests/sql/__golden__/naming-workspace`,
  `tests/sql/entity-renames.test.ts`). Name a table's index or policy after
  the table (`${ctx.tableName("comments").name}_read`), so it follows the
  rename. Parameter names stay, and so do block-scoped names that start with
  `bsb_<block>_` (constraints, storage policies, settings) and storage paths,
  because renaming them would orphan the old objects or files. Add the module's keys to
  `OPERATIONS` and `MODULE_PERMISSION_SCOPES` in
  `src/sql/modules/permissions-model.ts`, and to `DEFAULT_ROLES` when a default
  role should hold them. Declare the keys on the manifest's `entities.<key>.permissions`
  as `<block>.<entity>.<verb>` (ADR 0799), so
  `gen.permissionCatalog` writes the catalog rows and the default grants; a new
  block never needs a hand-written catalog migration.
- Every entity a user can rename goes in `NAMES.entities` (ADR 0060): its
  table, its `singular`, `primary: true` for the one a bare string renames,
  and `subject` when it registers as a subject. Event types, hooks, payload
  keys and client methods derive from the singular, so a rename reaches all
  of them; `tests/core/entity-naming.test.ts` and
  `tests/sql/resolved-names.test.ts` cover the renamer.
- `upgrade` renames an installed block's objects when its entities
  change (`src/sql/entity-upgrade.ts`): it renders the module under both
  names and pairs the created objects by position, so a module whose object
  list depends on the entity name gets refused. Keep the order of created
  objects independent of names. A table or column a release renames goes in
  `NAMES.migrations` (`from`, `table`, `was`, `columns`) instead of a
  hand-written upgrade step, so the rename follows the app's config.
- Upgrades start at 0.95 (`src/sql/upgrade-floor.ts`). A step or move goes
  in only with a version bump past the module's `UPGRADE_FLOOR_VERSIONS`
  entry, and `tests/sql/upgrade.test.ts` fails on one below it. Never edit
  that map to follow a bump; it changes only when the floor release moves.
- A table that holds a user's or a tenant's rows declares `lifecycle: {
  user, tenant, purge }` (logical column names) in its `NAMES` entry, so the
  `data-lifecycle` module exports and purges it. Secrets that only the
  tenant's purge should delete take `export: false`; `omit` lists columns
  an export leaves out. A `credential_ref` column goes in `credentials`
  (with `credentialSubject: "user"` when the ref is stored per user): exports
  leave it out and the organization purger revokes it before the purge.
  `tests/sql/credential-columns.test.ts` fails on one that isn't declared.
- Exports and purges run as `service_role` with its own privileges, so every
  table needs `lifecycleGrant(table)` from `src/sql/shared.ts` after
  `enable row level security`, or a wider grant of its own.
  `tests/sql/service-role-grants.test.ts` fails on a table without `select` and
  `delete`; a table that leaves them out on purpose goes in its `EXEMPT` list
  with the reason. An append-only guard that refuses deletes calls
  `purgeBypass` first, and a trigger that fires on such a delete may only call
  functions `service_role` can execute.
  `data-lifecycle-privileges.integration.test.ts` exports and purges every
  installed table. The same unit test fails on a table with a tenant column
  that no `lifecycle` lists; one that stays out on purpose goes in `UNLISTED`
  with the reason.
- `ctx.of(name)` renders one instance of a block. SQL that must reach every
  instance, as `data-lifecycle` does, loops over `ctx.everyInstance()`.
- A table behind an option goes in `NAMES` with `omitUnless` or
  `omitUnlessSet`, so `lifecycle` can list it. `keepsName` keeps its name when
  the entity is renamed, and `tenantOf` reads the tenant column's name from
  the table it belongs to.
- A status column is declared in the module's `machines`
  (`<module>-machines.ts`, ADR 1434): the check comes from `statesCheck`, the
  guard, the history and `<entity>.status_changed` from the generator. A
  function still raises its own code first; the guard is what holds for a
  direct update. `tests/sql/status-columns.test.ts` fails on a hand-written
  status check outside `status-columns.json`, which only gets shorter.
- Events go through `ctx.record({ type, payload, subject, tenant, key, audit })`,
  which is `null;` without the `outbox` and `audit` modules, so it can stand
  alone as a statement. Never pad a helper with `|| "null;"`, and compare
  with `NOTHING` from `src/sql/shared.ts`, not `""`.
- `audit` is required: a security-relevant action passes one of the shared
  categories in `AUDIT_CATEGORIES` (`src/sql/context.ts`), and a content or
  status event passes `audit: false`. Don't call `audit_event` by hand.
  `audit_event` is revoked from `authenticated`, so the record must run in a
  `security definer` function or trigger (`recordTrigger` in `shared.ts`).
  `audit-everywhere.integration.test.ts` checks one entry and one event per
  action; add the action there.
- Every outbox event type a module records is declared in `NAMES.events`
  (`BlockSqlEvents`): its subject collection (a kebab-case plural), the
  payload keys and `retries` when a retried call can record it again, which
  then needs a `key`. `ctx.record` throws for an undeclared type or a
  mismatch. Add the type and its data to the block's `events.ts`
  (`src/blocks/<name>/events.ts`: the map type and its `defineEvents` value),
  type the module's `EVENTS` as `BlockSqlEvents<NameEvents>`, and add the row
  on `extending/events.mdx`; `tests/sql/event-catalog.test.ts` and
  `tests/blocks/conformance.test.ts` check them. Then run
  `pnpm regen event-catalog`: the JSON Schemas come from the map's types, so a
  payload type is the only place to describe its keys, with a comment on a key
  that needs one. A new key keeps the version. The generator refuses any other
  change until the event says `event<T>({ version: 2 })` (ADR 1420). Names are
  `<entity>.<past_tense_verb>`, the payload is camelCase and carries
  `organizationId` when the event has a tenant. Use `memberAddedRecord`
  from `shared.ts` for `organization.member_added`.
- A module notifies users only through `ctx.notify`, never by writing
  notification rows.
- In PL/pgSQL, `perform` resets `found`, so `delete ...; ${record}; return
  found;` returns the record's `found`. Check `found` before the record.
- A module reads another module only through `ctx.installed(name)` and
  `ctx.of(name)`, and only one it lists in `requires` or `integrates`; both
  throw for any other name. Prefer `integrates` and a helper that does
  nothing without the module (`ctx.notify`, `ctx.enqueue`,
  `ctx.entitlements`, `ctx.staff`) to a hard requirement. The matrix in
  `blocks/index.mdx` is checked against both lists by
  `tests/cli/docs-drift.test.ts`.
- Shared SQL lives in `src/sql/shared.ts`: `raise`, `userGrant`,
  `serviceGrant`, `lifecycleGrant`, `serviceOnly`, `sha256Hex` and `pageSize`.
  Don't copy them into a module.
- Raise errors with an `errcode` and a `hint` such as `API_KEY_FORBIDDEN`;
  the TypeScript side passes the hint through as the `DbError` hint. A
  conflict with the record's state ("already decided", "already open") uses
  `conflict(hint, message)` from `shared.ts`, which raises SQLSTATE `PT409`:
  PostgREST answers 409 and `mapDbError` returns a `conflict` (ADR 1090).
- Module functions never create temporary tables. `supabase db lint` runs
  plpgsql_check, which reports a table created at runtime as missing
  (42P01) and fails every adopter's lint; use a `materialized` CTE instead.
- Hooks are named `before_<entity>_<action>` and `after_<entity>_<action>`
  (ADR 0015), declared in `NAMES.hooks` and called with `ctx.hook`. A
  mutating function of a module listed in `tests/sql/block-hooks.test.ts`
  gets both; add a new module there once it supports extension.
- A managed table that accepts app columns reads the ones app files add
  through `ctx.extraColumns(table, reserved)`, which skips names the module
  uses. The module never adds them (ADR 0256, ADR 0257).
  A write that takes them as a separate argument uses `extraFieldsArg`
  from `shared.ts` for it: the parameter is always `fields jsonb default
  null`, and `drop` goes before the function so a table with or without app columns never leaves two overloads (`tests/sql/extra-fields-overloads.test.ts`).
- Every new module installs next to every other one with the default
  config: `sql-modules.integration.test.ts` installs them all into
  `better_supabase`, and the pg-delta round trip diffs them.

## The manifest

Every block has one `src/blocks/<name>/manifest.ts` (ADR 0029), built with
`defineBlock` and exported as `<camelName>Block` from the block's `index.ts`,
and listed in `src/blocks/registry.ts` and `tests/blocks/all-blocks.ts`. A
block with only SQL gets a directory with just the manifest (and
`events.ts` when it records events).

- Code several blocks share but that has no SQL module of its own (money
  and the providers in `src/commerce`) lives outside `src/blocks`, which
  holds only blocks.
- `sql` lists the SQL modules it installs; every module belongs to exactly
  one block. `options` holds the module's schema from the block's
  `options.ts` (`blockOptions`), with one `option.*` per key in
  `NAMES.options`, and `src/blocks/options-registry.ts` lists it. Mark an
  option `client: true` when the TypeScript side reads it too: `gen`
  writes it to `blocks.generated.ts` and `defineBlocks` passes it to the
  creator. Run `pnpm --filter better-supabase gen:config-schema` after a
  change, which rewrites `schemas/config.json`.
- `events` is the block's own map from `events.ts`. Never add a type to a
  shared map in core.
- `schemas` holds a Standard Schema `input`, `change` and `listFilter` per
  entity from the block's `schemas.ts`, built with `entitySchema`.
  `tests/blocks/entity-schema.test-d.ts` checks each one agrees with the
  client's types, and `renameBlock` renames their keys.
- `entities` declares each entity the block owns, by singular noun
  (ADR 0689): `mutability` (`editable`, `append-only`, `state-machine` or
  `read-only`) and, per method, `emits`. A new block declares them, and a
  mutating method that records no event goes on `tests/blocks/emit-gaps.ts`
  only with a reason in review. `pnpm regen catalog` regenerates the entity matrix in
  the audit report.
- `consumes` and `provides` name ports from `src/blocks/ports.ts`
  (`notifier`, `files`, `attachments`, `workflows`, `sink`). A block reaches
  another block only through a consumed port: never import or call a
  sibling's creator. A new port goes in `BlockPorts` and the `createBlocks`
  port list, with a row on `blocks/create-blocks.mdx`.
- `create` is the creator itself, `create<Name>`, so the conformance test
  can read its name. Options a sibling used to need (a notification type, a
  sink's events) are the creator's own options, set with `.with(...)`.
- `category` and `recipes` feed the catalog and `/recipes`
  (`scripts/build-catalog.ts`, `scripts/build-recipes.ts`).

`tests/blocks/conformance.test.ts` checks the contract over every manifest,
with allowlists of today's exceptions. Fix a block to take it off a list;
never add a new block to one.

## The TypeScript side

- `src/blocks/<name>/<name>.ts` holds the code and `index.ts` only
  re-exports (add the entry to `PURE_BARRELS` in `tests/entries.test.ts`).
- Calls go through a `BlockTransport` with `blockCall` from
  `src/core/block-helpers.ts` (re-exported by `src/blocks/shared.ts`), and
  return `AsyncResult`. Row coercers (`textOf`, `recordOf`,
  `optionalInstant`, `enumOrThrow`), `pageOf` and `injectableOf` live
  there too; don't copy them into a block.
- Options use `mappers` for error mappers and `{ limit, cursor }`
  (`CursorPageOptions`) for pages. An injectable function or object takes an
  optional `apiVersion: 1`, checked with `injectableOf`, and gets a kit in
  `src/testing/injectables.ts`.
- Extension (ADR 0015): the client returned by the creator is wrapped with
  `withBlockHooks(client, options.hooks, { block })`, and the options take
  `hooks?: NoInfer<BlockHooks<Client>>`. A block whose rows carry app
  columns takes a Standard Schema `fields` option and reads and writes them
  through `blockFields` (`src/core/block-fields.ts`), so a bad write is a
  `validation` error and a read is parsed. Internal calls between methods
  go through the hooked client, so hooks see them. Never redefine the
  extension helpers per block; re-export them from the block's `index.ts`.
- Time values are `Temporal.Instant` (ADR 0005). Stripe goes through
  `src/blocks/stripe.ts` (ADR 0009).

## Client state

- A block with UI state has a controller in `src/blocks/<name>/client.ts`
  built with `defineController` (ADR 0030). It takes the block client (or a
  `Pick` of it), `auth` and the ports it needs, and imports no React, DOM
  or React Native code; `tests/blocks/platform-neutral.test.ts` checks the
  whole import closure, so don't name a local `window` or `document` either.
- A platform need is a port in `src/client/ports.ts` with a web default in
  `src/client/web-ports.ts` and a native one in `src/client/native/ports.ts`.
  Native defaults take Expo modules structurally, never by import.
- The `/react` hook builds the controller with `useController` from
  `src/blocks/react-controller.ts`, passes callbacks through `useLatest`,
  and turns an input that changes often (a range, the subjects on screen)
  into an action such as `setRange` instead of a new controller.

## Record bindings

- A block that owns part of a record page declares it with
  `defineRecordBinding` in `src/blocks/<name>/record-binding.ts` and puts it
  on the manifest's `record`. A block has one binding, named by its key in
  the config, so two instances get two bindings.
- A binding write (`writes.<name>`) takes `{ input, run, permission? }`. Its
  input is a schema of plain JSON: `bsb.record(...).actions` exposes it as a
  Server Action, so a Temporal value or a class can't cross it.
- `pnpm regen catalog` records each binding's writes in the catalog (`record`).
  Add a write, then run `pnpm regen catalog` and the records golden test
  (`tests/cli/gen/records.test.ts`).
- A binding whose block needs more than the transport (attachments needs
  `storage`) gets it from the shared options `bsb.record` and
  `createRecordProvider` pass to every client. Add new needs there, not as a
  custom action in an example.

## The subpath

`package.json` `exports` and `publishConfig.exports`, the entry list in
`tsdown.config.ts`, `tests/bundle/baseline.json` (`pnpm size`), the export
snapshot (`pnpm regen exports`, then review
`api/exports.json`). The docs page that imports the subpath is what
`scripts/docs-drift.ts` checks.

## Docs and tests

- A page at `apps/docs/content/docs/(blocks)/blocks/(<category>)/<name>.mdx`,
  listed in that group's `meta.json`. The URL stays `/docs/blocks/<name>`.
  The category catalogs and `blocks/index.mdx` link to it, and the block is
  removed from `roadmap.mdx`.
- Unit tests for the module body (`tests/sql/modules/<name>.test.ts`) and the
  TypeScript side (`tests/blocks/<name>`), and an integration test that
  installs the module in a transaction and calls it as a user
  (`tests/integration/<name>.integration.test.ts`, with
  `tests/integration/block-session.ts`).
- `pnpm block:prove <name>` runs all of these for one block and prints what ran.
- A changeset.

## Filters an index can serve

Postgres never uses an index for `is not distinct from`, nor for a column
cast to text, so a block function that filters that way reads the whole
table on every call (ADR 1271).

- Match a nullable tenant with `notDistinct(column, value)` from
  `src/sql/shared.ts`. It renders `(column = value or (column is null and
  value is null))`, which the tenant-leading index serves. Use it in
  `where` and `on` only: as a boolean it yields null where the original
  yields false.
- Compare a text id with an id column through
  `better_supabase.try_column_type(value, (null::<table>).<column>)`
  (`tryColumnType` in `src/sql/column-type.ts`), never `column::text = value`.
  Text that is not a valid id matches no row, as before.
- A child table's tenant-leading index (`tenant, parent`) serves the
  composite foreign key but not a lookup by the parent alone. When a function
  reads the children of one parent without the tenant, add an index that
  starts with the parent column.
- `scripts/check-query-indexes.ts` (run by `check:naming`) counts both
  patterns in the rendered modules; `query-index-baseline.json` only shrinks.

The Next.js example runs the permissions catalog, teams and the other
blocks next to its own tables. Things it ran into:

- A block that reads permissions works with both modes of `permissions`:
  role tables and the catalog. Check a new one against the fixture, which
  runs the catalog (approvals didn't, until it was fixed).
- The catalog has no wildcard. A role lists each key, so a new key needs a
  line in every role that should have it.
- `teams` leaves `patch` and `restore` off. An app that edits a slug or
  restores an archived team sets `options: { patch: true, restore: true }`.
- `teams`, `contacts` (companies, people, locations, bank accounts,
  channels), `attachments` and `ledger` transactions have a unique
  `(tenant_id, id)` index (`tenantIdKey` in `src/sql/shared.ts`), so an app
  table can use a composite foreign key to keep its row in the same tenant
  (doctor BS217). The example still checks its team in a trigger
  (`customers_owner_team_check`).
- `db.permissions.roles()` returns permission keys as `string`, while
  `setOverride` takes the catalog's key union. Narrow the key at the edge
  (the MCP tool in the example casts it with a `SAFETY:` comment).
- Roles act on the active tenant only. A route that takes an organization
  id in its path compares it to `context.tenant` itself
  (`otherOrganization` in `api-resources.ts`).
- The permissions block ships no `Authorizer` for `createMcp` and
  `bsb.resources`, so their `permission` option can't use the catalog yet.

## Presets and instances

- A named preset in `src/preset/presets.ts` lists `blocks` and, for nouns or
  a second copy of a block, `instances` (`blocks` entries with `block`,
  `names`, `options`, `tables`, `on` and `uses`). Prefer an instance to a new
  table that copies another block's.
- After changing a preset, run `pnpm --filter
  @better-supabase/validation-presets gen` to refresh its wiring, and update
  the preset's row and page under `apps/docs/content/docs/presets`.
- A renamed export, type, subpath or environment variable gets a row in
  `api/naming.json` (the `naming` codemod and doctor BS260 read it). A removed
  one is gone with no alias; the release notes name it.

## After the block consistency audit

The block consistency audit and the example findings program are closed. Their
reports are archived in `docs/agents/archive/` (`block-consistency-audit.md`,
`block-gaps.md`, `example-findings.md`), and the generated entity matrix lives
in [`entity-matrix.md`](entity-matrix.md). New block work comes from the
prioritized list at the top of the roadmap page
(`apps/docs/content/docs/(reference)/roadmap.mdx`), not from lanes.

A block that adds the list contract follows ADR 1292 and the five-step recipe
under "The list contract" in `apps/docs/content/docs/(reference)/extending/blocks.mdx`.
Three things trip it: a list also needs a `get` (add the SQL function, its
contract, the client method, then `pnpm regen client-functions`), a
new `security-definer-functions` count raises `tests/sql/practices-baseline.json`
for that module, and the example's `better-supabase upgrade` rewrites the
`900_*.sql` schema files that the migration is diffed from.

- Never merge generated files by hand (`api/exports.json`,
  `tests/bundle/baseline.json`, fixtures, the examples' `src/lib/supabase/*`);
  regenerate them after each rebase.
- On a rebase conflict in `docs/decisions/README.md`, run `pnpm regen adr-index`; in the
  changelogs, keep both sides.
