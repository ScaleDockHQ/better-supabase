# Tooling

## Registry and versions

- Query the registry with `pnpm view <pkg> version` or `pnpm view <pkg> time --json`.
  Don't read `~/.npmrc` or other credential files.
- `minimumReleaseAge` in `pnpm-workspace.yaml` rejects a release younger than
  a day. Pin the previous release and move on; never lower the setting.
- Catalog entries are exact versions. A package the root uses goes into the
  catalog and into the root `devDependencies` as `catalog:`. The named
  catalogs `deps` and `peers` hold the ranges `better-supabase` publishes for
  its runtime dependencies and peers; use them there instead of `catalog:`, so
  apps don't get a second copy of a package they already have.

## TypeScript versions

The toolchain runs TypeScript 7.1 (`typescript` in the default catalog) with
the matching `oxlint-tsgolint` build; move both in the same commit, because
tsgolint embeds the compiler and refuses a mismatched one. The
`peerDependencyRules` entries `jsonv-ts>typescript` and
`@sveltejs/kit>typescript` move with them.

Consumers may use any TypeScript from 5.0 (the `typescript` peer), so the
published types stay checked on older compilers: `tests/types/ts-6` installs
6.0.3 (`ts6` catalog) and `tests/types/ts-7` installs 7.0.2 (`ts70`
catalog). The 7.0 leg of `pnpm typecheck:declarations` and the `ts7` column of
the type benchmark resolve the compiler through `tests/types/ts-7`, and the
`ts71` column through `tests/types/ts-7.1`, which runs the content mapper on
the toolchain's 7.1. Raising any of these is a breaking change for consumers,
not a toolchain bump.

When the toolchain moves to a new minor:

1. Run `pnpm typecheck`, the forced lint (`turbo run lint lint:root
   --force`, because the Turbo cache does not key on the tsgolint version) and
   `pnpm typecheck:matrix typecheck:declarations`. 7.1 rejects a distributed
   conditional branch that passes `T` to a generic constrained on the
   original `T` (`'B' is only assignable to the non-distributed 'A'`); the
   library had no such case when it moved to 7.1.2.
2. Run `pnpm regen event-catalog`. Its script reads the event types through
   `typescript/sync`, and a new compiler can order intersection members
   differently, which reorders properties in `schemas/events-v1.json`
   without changing the schema.
3. Run `pnpm typecheck:perf` and refresh the baselines when it fails, with
   the before and after numbers in the commit.
4. Decide separately whether `base.json` moves to a newer `target` or `lib`:
   runtime support on every WinterTC target decides it (invariant 6), not the
   compiler.
5. Check whether `SPEC_PINS.typescriptContentMapper` moved against the
   compiler's `schemas/contentmapper.schema.json`.

tsgolint has no `--runExternalCode`, and from 7.1 it rejects a `tsconfig.json`
with `contentMappers` instead of reading `.bsb` files as error types. So
`apps/examples/content-mapper` lints without type information through
`oxlint.untyped.config.ts` (Oxlint reads `options` only from the config it
starts with, so the file must not be a nested `oxlint.config.ts`), the root
config skips the folder, and `tsc --runExternalCode` checks its types.

## Scripts and hooks

- `pnpm verify` is the full gate, and CI runs all of it on pull requests and on `main` (ADR 1230). `pnpm check` is the local
  gate: lint, typecheck and mirrored tests of the changed workspaces. `pnpm check:format` is
  the old `ultracite check`.
- `pnpm fix` runs `ultracite fix`: Oxfmt and the Oxlint autofixes. The
  root `oxlint.config.ts` holds every rule; workspace configs extend it.
- Lefthook runs `ultracite fix` on staged files (120 s limit) and `pnpm check` (600 s) on
  commit and push, and commitlint on the message. Lefthook calls the binary in
  `node_modules/.bin`, so keep `lefthook.yml` and the `check` script in sync. The hooks skip
  during a merge or rebase.
- Commit headers stay under 73 characters and body lines under 101.

## Tests and coverage

- CI runs the unit suite in 18 shards with coverage on pull requests and on
  `main`, packed by `packages/better-supabase/tests/unit-durations.json`;
  the `coverage` job merges the blob reports and checks the thresholds below
  (ADR 1230). A red `main` opens the `main-red` issue.
- The `coverage` job also checks `scripts/unit-time-budget.json` (ADR 1230): a
  file twice and 5 seconds over its time, the library's summed time 15% over,
  or a test past half its timeout (capped at 20 seconds) that the budget does
  not list. `verify / test` and the Integration validation jobs check the
  validation projects' tests the same way. Refresh the budget only from cold
  runs, where the library's `test` task missed the Turbo cache, because a
  replayed blob repeats the old times. The budget keeps one section for runs
  with coverage (the library's shards) and one for runs without it (the
  validation projects). Download the `unit-times` artifact of two or three
  such runs and the `validation-times-*` artifacts, then run
  `node scripts/unit-durations.ts --write <every unit-times.json>`; it
  rewrites each section from the runs of its kind. To list new files and tests
  without a full refresh, run `--add` with the same files: it keeps every
  existing baseline, so one slow run cannot loosen it.
  `--pack` rewrites the shard packing from the same files, which moves files
  between shards, so refresh the budget from a cold run after a repack. Commit
  either with the reason.
- A slow runner's shard times go into the Turbo cache with the blob, so every
  later run on the same library inputs, re-runs and the release commit
  included, fails the time budget on the old numbers. Don't raise the budget
  for that. Dispatch the Release workflow on `main` with `force` (the default),
  which runs the gate without reading the cache, overwrites the entries, and
  publishes when it passes: `gh api -X POST
  repos/ScaleDockHQ/better-supabase/actions/workflows/release.yml/dispatches -f
  ref=main -F inputs[force]=true`.
- The Release workflow skips the gate for a version pull request merge when
  its first parent is the last green Release commit and every changed file,
  other than changesets and changelogs, matches once version numbers are
  masked.
- Coverage counts every file in `packages/better-supabase/src` (except
  `src/cli/bin.ts`), from unit tests only, with a separate threshold set for
  `src/cli/**`. Code that needs a database or the
  network gets a fake from `tests/fixtures` (`fake-sql`, `fake-pg-pool`,
  `fake-fetch`, `fake-storage`, `fake-connect`) or an injectable seam with a
  default, such as `connect(url, load)` or `createPostgres({ pool })`.
- The package's `test` script runs only the `unit` project, so a running
  local stack does not add integration coverage that CI never sees. Check
  coverage with `pnpm --filter better-supabase test`, not a bare
  `vitest run --coverage`.
- `thresholds.autoUpdate` rewrites `vitest.config.ts` when coverage grows
  (not in CI). Commit that change; never lower a threshold to make a run pass.
- Vitest caches results in `node_modules/.vitest-cache` at the repo root. When
  a run reports failures for code you have already fixed, delete that folder.
- `tests/types/perf` gates check time against a calibration program it
  checks first, so the baseline holds on machines of any speed. A time failure
  needs a rerun on a quiet machine before it counts: concurrent work doubles
  every wall time, and the native compilers check the calibration program in
  about 20 ms (ADR 0591).
- The CLI tests read the library's fixtures through
  `tests/cli/fixtures/library.ts`. The CLI imports the library only through
  its entry files (`src/sql/index.ts`, not `src/sql/registry.ts` or `src/sql/render.ts`), which the CLI
  build turns back into `better-supabase/*` imports.
- Property tests are named `*.property.test.ts` next to the example tests
  they extend and run through `assertProperty` in
  `packages/better-supabase/tests/fixtures/property.ts`, which fixes the seed
  and the run count. A failure prints the shrunk counterexample; turn it into
  an example test when you fix it. `tests/fixtures/sql-parse.ts` parses
  emitted SQL with the pinned `@supabase/pg-parser`.
- `tests/sql/render.property.test.ts` renders block sets from
  `tests/fixtures/block-configs.ts` (any declared option, schema, scope, id
  type, renamed tenant column, over the app's tables) and checks them with
  `sqlInvariantViolations` in `tests/fixtures/sql-invariants.ts`, which reads
  the parsed statements. A new option kind in `optionSchemaOf` needs an
  arbitrary there. A grant to `authenticated` counts as backed by a
  restrictive policy too: the tenant scope bounds the app's own policies
  (ADR 0099).
- `tests/standards` holds one conformance test per adopted standard. Tests
  that have an official JSON Schema validate against a vendored copy in
  `tests/standards/schemas`; `sources.test.ts` fails when a file's SHA-256
  differs from `SOURCES.md`. Ajv needs two adjustments, both noted there:
  the draft-04 SARIF schema has its `id` renamed to `$id`, and the OpenAPI
  schemas have `$dynamicRef` rewritten to a static `$ref`.
- The `index.ts` of storage, jobs, mcp, list, next, realtime, config, query,
  react and webhooks only re-exports; `tests/entries.test.ts` enforces it.
  Put code in a sibling module.

## Changesets and releases

- `pnpm version-packages` runs `scripts/root-changelog.ts` before
  `changeset version`, because `changeset version` deletes the changeset
  files the root changelog is built from.
- The release workflow opens the version PR with `pnpm run version-packages`
  and publishes with `pnpm run release` when `NPM_PUBLISH` is set.

## CI

- The composite action in `.github/actions/setup` connects the Vercel Remote
  Cache through OIDC (the job needs `id-token: write`), then installs Node and
  pnpm with the store cache. Composite actions can't read the `vars` context,
  so pass values in as inputs.
- `verify.yml` is a reusable workflow with a `fail-fast: false` matrix. Add a
  check there as a new matrix entry, not as a new workflow.
- A new `verify` step is a Turbo task: a workspace script, or a root script
  registered as `//#<name>` in `turbo.json`, with `inputs` that list every
  file it reads (`$TURBO_ROOT$/...` for files outside the workspace). Add it
  to the `turbo run` in the root `verify` script and to `verify.yml`. A step
  that times itself (`typecheck:perf`) runs in its own `turbo run`, after
  the parallel one.
- Turbo fails `lint` when code reads an env var that no `turbo.json` declares
  (`turbo/no-undeclared-env-vars`). Declare it in the `env` of the task whose
  output it changes, or in `globalPassThroughEnv` when it changes no output
  (`CI` and `NODE_ENV` are there; hashing them split the cache between CI,
  Vercel and laptops). There is no `globalEnv`, because every key in it
  invalidates every task. Keep the top-level `global*` keys: the rule does
  not read a `global` block.
- `typecheck` and `test` depend on `transit`, not `^build`. Workspace
  imports resolve to `src` through the `@better-supabase/source` export
  condition (tsconfig `customConditions`, Vitest `resolve.conditions`), and
  `publishConfig.exports` is the map that ships. A task that reads `dist`,
  such as the CLI's `bin.test.ts` or `tests/bundle`, declares `^build` in its
  workspace `turbo.json`. `lint` depends on `^build` too: oxlint resolves
  workspace imports through the default conditions, so it reads `dist`, and
  without the edge a lint raced the library build that was rewriting it.
- Never add a workspace package to the root `package.json`. Turbo hashes the
  root's dependencies into every task, so a root dependency on
  `better-supabase` made each library edit a cache miss everywhere. Root
  scripts and workflows run the CLI as
  `node packages/better-supabase/bin/better-supabase.js` (in a workflow,
  `pnpm better-supabase` after `pnpm install`). Add a new export to both maps;
  `tests/entries.test.ts` checks that they match.
- Turbo signs remote cache artifacts (`remoteCache.signature`). CI reads the
  key from `TURBO_REMOTE_CACHE_SIGNATURE_KEY` (at least 32 bytes); without it,
  local runs warn and use only the local cache.
- A `.vercel` link at the repo root (from `vercel link` or `vercel env pull`)
  makes `withEve` read the root `vercel.json`, whose services have no eve
  service, so `next typegen` in `apps/examples/eve` fails the `lint` task with
  `vercel.json already defines services`. CI has no link. Locally, set the
  folder aside outside the repo for the run (`mv .vercel /tmp/bsb-vercel`; a
  renamed folder in the repo is no longer gitignored) and put it back after.
- A commit that stages only generated files (the examples' `src/lib/supabase/*`)
  fails the `fix` hook with "No files found to lint", because Ultracite ignores
  them. Stage one linted file with it, such as the changeset or the note that
  explains the regeneration.
- A new shared root config goes in the `inputs` of the Turbo tasks that read
  it, not in a global key: `globalDependencies` misses the cache for every task
  (ADR 0211).

## Dev loop and local stack

- Start the example with `pnpm dev:example` from a persistent shell. It builds
  the example's dependencies through Turbo, then runs `next dev` on this
  shell's own output, because Turbo's pipe closes with its session and a
  server writing to it loops on `EPIPE` (EX-309, EX-704). A shell that ends
  (a one-shot tool call) also ends `portless run` and its server (EX-107,
  EX-214, EX-316); run it as a background job of a shell that stays open.
- The dev scripts run `dotenv -o`, so `.env.development.local` and `.env.local`
  at the root override variables a shell exported earlier (EX-819). Never copy
  an env file between worktrees; `node scripts/worktree-setup.ts` copies the
  main checkout's files without the stack keys, and `pnpm env:local` writes the
  stack's keys, `WORKFLOW_TARGET_WORLD` and `SUPABASE_JWKS` into the root file
  and the example's copy (EX-056, EX-207, EX-1021).
- `worktree-setup` also copies the git-ignored `supabase/signing_keys.json`, so
  `SUPABASE_JWKS` matches the keys the stack signs with. With `--db` it first
  stops the stacks of merged branches (`pnpm supabase:prune --apply`), because
  macOS allows 32 SysV segments (`kern.sysv.shmmni`) and each native stack holds
  some (EX-106, EX-430, EX-902). `pnpm supabase:prune --segments` shows the
  count; the data of a stopped stack stays.
- `portless run` prefixes a linked worktree's branch, so the URL is
  `https://<branch>.example.localhost` there and `https://example.localhost` in
  the main checkout; read it with `pnpm exec portless get example` (EX-051).
- When another worktree's `portless` run drops the route and the URL answers
  `No app registered` (EX-505, EX-605, EX-820, EX-903), start the server on a
  fixed port and register it: `PORTLESS_URL=<url> PORT=<port> HOST=localhost
  pnpm -C apps/examples/nextjs exec next dev -p <port>` and
  `pnpm exec portless alias <name> <port>`. Without those three variables the
  locale rewrite proxies to `https://localhost` and fails with `EPROTO`
  (EX-512). `portless run` refuses a name that has an alias until
  `portless alias --remove <name>` runs (EX-316, EX-820).
- After a branch switch under a running `next dev`, a route can fail with
  `module factory is not available`, and a Turbopack state marked `stale` or an
  orphaned server survives (EX-313, EX-903). Stop the server and start it again.
  The cause is in Next.js, so these two stay deferred.
- `syncStepLibrary` runs once at start-up: restart the dev server after
  `supabase db reset` (EX-208). `pnpm supabase:reset`, `worktree-setup --db` and
  `dev:example` insert the generated page seeds, so the periods, commissions,
  referrals and invitations pages are not empty after a reset (ADR 1033).
- `next dev` keeps the previous copy of a route in a hidden Activity, so a
  `data-testid` can match twice; select the visible one (EX-1020).
- Cursor's browser tabs are shared between workers. Use a private browser with
  `agent-browser --session <name>` (EX-511). From agent-browser 0.44.0, `fill`
  sets a native date input (vercel-labs/agent-browser#2687). Older releases
  left it empty and reported success: set its value in the page with `eval`
  and dispatch `input` and `change` events (EX-606).
- The `shadcn` MCP does not see the ReUI registry from the repository root; run
  the `shadcn` CLI in `apps/examples/nextjs` (EX-050).
- The Playwright specs leave their timings in
  `apps/examples/nextjs/perf-results/example-perf`, outside the `test-results/`
  folder Playwright clears at the start of a run, so `pnpm example:perf-report`
  keeps its numbers. Run the specs with `--workers=1` for timing (EX-1507).
- `pnpm fix` on a checkout without `.next/types` treated the `as Route` cast in
  `apps/examples/nextjs/src/i18n/routing.ts` as unnecessary (`Route` is `string`
  until Next writes the typed routes) and removed it, which broke typecheck. The
  example's `oxlint.config.ts` turns that rule off for the file. Don't commit
  with `LEFTHOOK=0`; if `pnpm fix` rewrites an unrelated file, fix the rule.
