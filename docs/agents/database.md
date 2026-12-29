# Database

The local stack in `supabase/` is a test fixture: the examples, the integration
suite and codegen all run against it. `supabase/schemas` is the source of
truth, and `supabase/migrations` holds reviewed migrations generated from it
by pg-delta (`docs/decisions/0006-pgdelta-and-native-stack.md`).

The history starts at one pg-delta baseline (ADRs 0027 and 0687). After pulling a
change that resets it, run `pnpm supabase:reset`; a stack migrated with the
old history lists the old migrations as remote-only.

## Layout

`supabase/schemas` uses the layout `supabase db schema declarative generate`
writes: one file per object at `<schema>/<kind>/<object>.sql`, for example
`public/tables/customers.sql` or `rbac/functions/authorize.sql`. A table's
file holds its grants, comments, policies and triggers, and a function's
file holds its revokes and grants. Extensions are in `_cluster/extensions/`,
types in `<schema>/types/`, and the `storage.objects` policies in
`storage/tables/objects.sql`. The SQL module files are in
`_better_supabase/` (see below).

## Changing the schema

1. Edit the object's file, or add one at `<schema>/<kind>/<object>.sql`.
   pg-delta orders the files by dependency, so a file never has to sort
   before the objects it uses.
2. Run `pnpm supabase:diff <name>` and review the new migration. The stack can
   keep running: the sync diffs the files against the migration history in a
   shadow database, not against the live one.
3. Run `pnpm supabase:reset:library`, `pnpm supabase:test` and
   `pnpm test:integration`, then `pnpm regen`. CI runs the pgTAP files on the
   library seed; they pass after `pnpm supabase:reset` too, because each file
   makes its own rows, in an organization of its own when the example rows
   would change a count. Scope a count to those rows, never to a whole table.

`database.yml` runs the same sync with `--exit-code` and fails when the files and
the migrations differ, so a schema edit without its migration never reaches `main`.

The same job lints the migrations a change adds or edits with squawk (the
`squawk-cli` catalog pin, rules in `.squawk.toml`), and so does `pnpm check`
for the changed migrations, with the same config. Fix a finding, or put a
`-- squawk-ignore <rule>` comment with the reason above the statement when the
table is new or small. `database-drift.yml` compares the hosted develop and
production databases with `supabase/migrations` every night, both the recorded
history and the schema; it runs only for an environment whose
`DEVELOP_DATABASE_URL` or `PRODUCTION_DATABASE_URL` secret is set.
`supabase-latest.yml` builds and tests against the newest Supabase packages,
and its `next` job against supabase-js on the `next` dist-tag; that job may fail
without turning the run red. Both move the whole workspace: with the new version
only in the library, the examples compile against two `SupabaseClient` classes
and fail with TS2589 and "Property 'supabaseUrl' is protected". Since 2026-05-11
`next` has been 3.0.0-next.29, which predates 2.120 and lacks `purgeCache`, the
bucket lifecycle and versioning methods, `replication_ready`, `recoveryCodes`
and `tracePropagation`. The library calls them, so it can't typecheck against that
release, and the job stops after a notice until a newer pre-release is out.

A module template that changes only a function body needs a migration in
`tests/validation-declarative` and `tests/validation-lienlink` too. Their
`functions.test.ts` compares the bodies on every pull request; the sync itself
needs Docker and runs in `nightly.yml`.

### After merging main into a branch

Each block declares its tables and permission keys in its own SQL file, as
`better_supabase.block_manifest_<block>()`, and another instance of a block in
`block_manifest_<instance>()`. The shared functions, such as
`data_lifecycle_tables`, `request_subject_export` and `operation_permission`,
read every manifest when they run, so adding a block doesn't change them, and two
branches that each add one usually merge without a migration (ADR 1464).

A few functions are still one body built from the installed blocks:
`fiscal_stamp` and `archive_fiscal_rows` (blocks with fiscal rows),
`seed_tenant_defaults` (blocks with defaults), `erase_data_subject` (blocks
with a `lifecycle.erase` mode), `create_api_key` and `rotate_api_key`, and
those in the ADR's list. When both branches add such a block, run
`pnpm supabase:diff` once, after the last merge and right before the push, and
check that a second diff reports no schema changes. A pushed migration never
changes, so a migration per merge stays in the history for good: the fourteen
`*_merge_feature_blocks.sql` files, 2.4 MB together, are from before the
manifests.

Don't add a body like these. A shared function that needs something from every
block reads it from the manifests: add the field to `BlockManifest` in
`src/sql/block-manifest.ts`.

## What the diff misses

pg-delta captures tables, views, functions, triggers, policies, grants and
comments. Put these in a hand-written migration instead:

- Data: `insert` into `rbac.role_permissions` or `storage.buckets`. A data
  statement inside `supabase/schemas` is an error.
- Role settings (`alter role ... set`) and `notify pgrst`.
- Extensions in a schema pg-delta doesn't manage (`pgmq`, or `extensions`).
  `upgrade` writes a module's extensions that no migration creates into a
  `_better_supabase_extensions.sql` migration stamped before the schema
  migration you generate next, and `add --adopt` refuses to run while one is
  missing. Doctor BS321 warns about an extension no migration creates.
- Event triggers under `-s <schemas>`: they belong to no schema, so a filtered
  sync keeps only those whose function is in a listed schema, and a trigger on an `auth` table never. The module data files repeat
  the event triggers, and doctor BS323 reports one the database or the migrations lack.
  `upgrade` writes them, and the triggers on `auth` tables, to
  `900_better_supabase_999_unscoped.sql` (module `unscoped`), not into the
  module files.
- Objects in `auth`, `storage` or other Supabase-managed schemas, except
  policies and triggers whose function lives in your own schema.
- Object kinds pg-delta doesn't track (casts, operators, text search
  configurations). Their SQL also goes in `supabase/schemas/_custom/` so
  dependent objects still resolve; `--strict-coverage` fails until it does.

A generated schema file never holds a `do` block a diff could replace. A repair
for an older install is written only when `ctx.rerunnable` is set, and a
statement that changes rows goes to the module's `data`.
`tests/sql/static-ddl.test.ts` counts what is left (ADR 0400). A count may not
grow. The counts of `tests/sql/practices.test.ts` must equal their baseline, so a
change that lowers one runs `pnpm regen practices` in the same commit (ADR 1399).

pg-delta also loads `supabase/schemas/_custom/` into its shadow database and
then rejects any managed table that has rows, so `_custom/` can't hold data
either. The SQL modules write their rows and role settings to
`supabase/better-supabase-data/` instead, and `better-supabase add --adopt`
turns them into a migration stamped after the newest one.
`tests/integration/pgdelta-roundtrip.integration.test.ts` runs every block
module through the sync on a second, legacy Docker stack (ports 56420 to 56422) when the Supabase CLI and Docker are available.

The `900_better_supabase_*` files in `supabase/schemas/_better_supabase` and
`supabase/better-supabase-data` are SQL modules that `better-supabase upgrade`
writes from `apps/examples/nextjs` (its `sql.dir` points at
`supabase/schemas/_better_supabase`). Never
edit them by hand. When a change touches one of those modules, run
`pnpm regen fixture-sql`, then `pnpm supabase:diff <name>`, and `add --adopt`
from `apps/examples/nextjs` when the data files changed. The example's `gen:check` fails while they are stale.

`supabase/snapshot.json` is the only snapshot: the CLI and generator tests
and `scripts/gen-fixtures.ts` read it. Refresh it from a freshly reset stack
(`pnpm supabase:reset`, then `pnpm regen snapshot fixtures clients`), never
after the integration tests, which install every SQL module into the same
database. The database workflow
runs `gen --save-snapshot --check` on its fresh stack, and the library's `gen:check`
fails while the fixtures are stale.

Managed block defaults follow the repo standard (hashed tokens, Vault secrets,
`text` ids, the module's CloudEvents sources). A shape that only an existing app
needs belongs in a migration-only option, never in a managed default. When an
adopter needs a weaker value, add it to `src/sql/migration-options.ts`, so the
config accepts it only over the app's own tables and doctor warns about it
(BS314). `ownership: "adopt"` was removed in 0.15; a block leaves alone every
table the schema already has.

Read every generated grant. pg-delta writes the full privilege state, so a new
table can come with grants to `anon` you didn't intend. Each fixture table
grants to the roles it needs in its own file; there is no bulk
`grant ... on all tables in schema`.

The fixture's own rows and role settings (RBAC role permissions, the
`customer-logos` and `avatars` buckets, the PostgREST aggregates setting)
are in the `_fixture_data.sql` migration. A new one goes in a new
hand-written migration.

pg-delta writes a renamed column as `drop column` and `add column`, which loses
the rows. Edit the new migration to `alter table ... rename column` (and
`rename constraint` for a foreign key named after the column) before you
commit it, and declare the rename in the module's `NAMES.migrations` so
`upgrade` writes the same rename for apps. The diff that follows a reset then
reports no changes.

When `pnpm supabase:diff` writes the same migration after every reset, look
for an expression Postgres rewrites. `x between a and b` inside an `and`
chain comes back from the catalog as `x >= a and x <= b`, so the diff never
converges; write the comparisons out (`usernameCheck` in
`src/sql/modules/profiles.ts`).

The access contract (`better_supabase/functions/can_user.sql` and the other
`better_supabase/functions/` files it calls) must answer `can_user` for
the configured `blocks.permissions.options.scope` (`organization` by
default) as well as `tenant`. The invitations module rechecks the inviter
with that scope, and a contract that answers only `tenant` rejects every
acceptance as `INVITATION_INVITER_REVOKED`.

## Checking that nothing changed

A pg-delta export compares grants, comments and triggers as well as tables:

```bash
pnpm exec supabase db schema declarative generate --output-dir /tmp/before
# change the schema, then reset
pnpm exec supabase db schema declarative generate --output-dir /tmp/after
diff -r /tmp/before /tmp/after
```

The export changes nothing in the repo; never point it at `supabase/schemas`.

## The stack engine

The fixture runs on the Supabase CLI's stack engine (`experimental.stack.enabled`
in `supabase/config.jsonc`, ADR 0032). `pnpm supabase:start` creates the stack
on the native runtime, without Docker. The runtime is fixed when a stack is
created, and a plain `supabase start` picks Docker when it is running.

- The engine keeps one stack per checkout and branch, with its own ports and
  database, so two worktrees run side by side. Switching branches opens
  another stack: run `pnpm supabase:start` and `pnpm supabase:reset` again.
- Nothing may hardcode a port. `pnpm supabase:start` runs `pnpm env:local`,
  and code reads `SUPABASE_URL` and `SUPABASE_DB_URL`
  (`tests/integration/stack-env.ts` in the integration suite). `pnpm test:integration` and `pnpm db:gen` load
  `.env.development.local`.
- `supabase status --env --output-format json` prints the URLs and keys.
  `SUPABASE_EXPERIMENTAL_STACK_ENABLED=0` turns the legacy Docker engine back on;
  its status needs `-o json` instead, and `scripts/env-local.ts` reads both.
- Since CLI 3.1.0 its Realtime allows the private-channel joins the
  integration suite makes, so those tests run on every runtime.
- On the native runtime, `pg_net` reaches the host at `127.0.0.1`, not
  `host.docker.internal`.
- Services start on first request and stop when idle; `supabase start --eager`
  starts all of them and turns the idle stop off.
- A stack keeps running after its shell exits. `supabase stack list` shows
  every stack on the machine, `supabase stop` stops the current one and
  `supabase stack stop --stack <id>` or `supabase stop --all` stops others.
- Each running stack holds a shared memory segment, and macOS allows 32 on
  the machine (`kern.sysv.shmmni`), so `supabase start` fails once a few
  dozen worktrees and branches have run a stack. `ipcs -m` counts the
  segments. `pnpm supabase:prune` lists the stacks of branches merged into
  `main` in this checkout and its worktrees, and `--apply` stops them; it
  keeps their data. Stop other idle stacks with `supabase stack stop --stack <id>`.
- A new worktree has no `supabase/signing_keys.json` (it is gitignored);
  `pnpm supabase:start` and `pnpm supabase:reset` create it.

## Integration tests leave objects behind

The integration suite creates functions and tables in the local database (for
example `better_supabase.tenant_entitlements`). Run `pnpm supabase:reset`
before `supabase db lint` or a schema export.

## Supabase CLI 3 and agents

After editing `supabase/config.jsonc`, run `pnpm exec supabase config validate
--output-format json` and fix every error. CLI 3 runs `db`, `migration`,
`inspect` and `gen types` against the local stack unless you pass `--remote`.
Never pass `--remote` to a command that changes data, or `--yes` to any
command, without the user's approval for that run. Read hosted state with
`supabase logs --remote` and `supabase db query --remote --read-only`.
