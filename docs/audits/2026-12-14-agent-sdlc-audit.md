# Agent SDLC audit, 14 December 2026

This report audits how well this repository lets coding agents ship changes without a person checking each attempt. It follows the five questions of the "Reinventing the SDLC around superintelligence" guide: what the codebase teaches agents, what agents can observe, where formal methods pay, which prose rules earn their place, and which feedback loop to build first. It proposes work and changes nothing else.

**Scope:** `origin/main` at `b63b5819`, 7,543 commits from 24 September to 14 December 2026. **Method:** `rg` counts over the tree, `git log` over the full history, the GitHub API for the 300 most recent pull request workflow runs and the 100 most recent review comments, and a cold start of the toolchain in a fresh cloud container (4 CPUs, 15 GB). Counts exclude `node_modules`, `.next` and `dist`.

## Summary

The repository already sits high on the pyramid of constraints. It has 26 `check-*` scripts, 217 golden SQL files, 359 pgTAP files, 13 validation projects and 43 Playwright specs, and its prose rules total 30 KB. Lint suppressions are not the problem here: all 582 file-level disables sit in generated files, and the library source carries 225 targeted ones.

The cost sits in four other places.

1. **Stale outputs reach CI.** 56 of the 400 most recent fixes regenerate a baseline, snapshot or generated file. `pnpm check` skips generated files and runs none of the `--check` gates, so each of these is found one CI round late. On pull requests the `CI` workflow failed 36 times and passed 32 times between 12 and 14 December.
2. **Hand-kept lists and free-text SQL.** A 2,789-name list, a 157 KB one-line data file and 778 hand-written record lookups are the patterns agents copy.
3. **A cold start that fails three times.** `pnpm supabase:start` needs an install, a library build and a signing key first, and no agent-facing page says so.
4. **No generated inputs.** No property-based test exists, and the SQL emitters are checked at two fixed configurations each.

## 1. The codebase agents inherit

### Suppressions

| Pattern                                                     | Total | Outside tests | Note                                                                            |
| ----------------------------------------------------------- | ----- | ------------- | ------------------------------------------------------------------------------- |
| `oxlint-disable` and `eslint-disable`                       | 1,552 | 845           | 582 are file-level comments in generated files                                  |
| the same, in `packages/better-supabase/src`                 | 225   | 225           | 28 `anti-slop/no-chained-type-assertions`, 21 `no-explicit-any`, 21 `max-lines` |
| `typescript/require-await` disables                         | 94    | 94            | 90 in `apps/examples`                                                           |
| `@ts-expect-error`                                          | 232   | 1             | type tests, as intended                                                         |
| `@ts-nocheck`                                               | 24    | 24            | all in `apps/examples`                                                          |
| `as unknown as`                                             | 711   | 48            | 28 real casts in the library source, each with a disable and reason             |
| `describe`, `it` or `test` with `.skip`, `.only` or `.todo` | 3     | 3             |                                                                                 |

The one cluster worth a config change is `typescript/require-await` in `apps/examples`: 90 suppressions for one conflict (a `"use cache"` function or a Server Action must be async). An override for the example's action and cache files removes them and the line agents copy.

### Mistakes traced to their source

The sample is the 400 most recent `fix` commits (21 November to 14 December), clustered by subject.

| Category                                                | Fixes | The pattern that teaches it                                                                                              |
| ------------------------------------------------------- | ----- | ------------------------------------------------------------------------------------------------------------------------ |
| Stale generated output, baseline or snapshot            | 56    | At least 11 separate regenerate commands, and `GENERATED` in `scripts/check-changed.ts:25` skips those files in the hook |
| Doctor rule false positive or negative                  | 27    | 153 fixes in `packages/better-supabase/src/cli/doctor` since September, tested by examples only                          |
| A foreign tenant's record told apart from a missing one | 25    | `if not found then` appears 778 times in 282 files under `src/sql`; the safe `recordGuard(` appears 72 times in 67 files |
| Hand list out of sync                                   | 16    | `CLIENT_FUNCTIONS` in `src/sql/client-functions.ts` holds 2,789 names as space-separated strings (277 commits, 21 fixes) |
| Naming rule                                             | 15    | `check:naming` runs only in `verify`                                                                                     |
| Unused export                                           | 14    | `knip` runs only in `verify`                                                                                             |
| Migration lint                                          | 14    | Squawk runs only in `.github/workflows/database.yml`; 48 `squawk-ignore` lines sit in 20 of 381 migrations               |
| Migration version sorts before the newest on `main`     | 10    | `check:migration-order` runs only in `verify`                                                                            |

Three findings behind the table:

- **`pnpm check` is the hook, and the cheap gates are not in it.** It runs the formatter, the linter, the type checker and mirrored tests. `catalog:check`, `recipes:check`, `gen:check`, `knip`, `check:naming` and `check:migration-order` run only in `verify`, which `AGENTS.md` reserves for CI. Four of the eight categories above are caught by one of those scripts.
- **`packages/better-supabase/src/cli/error-codes.data.ts` has no writer.** It is 157 KB on one line, `tests/cli/error-codes.test.ts` compares it to a scan, and no script under `scripts` writes it. Agents edit a minified line by hand (116 commits, 32 fixes).
- **Some baselines cannot be produced locally.** `tests/next-build/server-baseline.json` changed in 345 commits, 193 of them regenerate commits, and server sizes differ between machines. An agent has to guess the CI number or wait for the failure.

The human review layer confirms the pattern. Of the 100 most recent review comments, 84 are doctor findings posted by code scanning and 16 are replies. Twelve replies are the same sentence: the migration keeps a plain `create index` as an accepted BS229 warning, because the CLI runs the migration in one transaction. A correction that is answered the same way twelve times belongs in the rule: BS229 should not fire on a migration that runs in a transaction.

### Cleanups a senior engineer would make first

1. **One `pnpm regen` and path-selected `--check` gates in `scripts/check-changed.ts`.** When a change touches `src/sql` or `src/blocks`, the hook runs the catalog, recipes and generated checks. This targets the largest fix category and the most common CI failure.
2. **Generate the hand lists.** `tests/sql/api-schema.test.ts` already derives the client function names with `clientCalls()`, so `CLIENT_FUNCTIONS` can be written by a script. Add a writer for the error codes.
3. **A `loadRecord()` SQL helper that emits the lookup and the guard together**, then a ratchet on the count of bare `if not found then`. `tests/sql/record-leaks-ratchet.test.ts` reads 208 of 217 goldens today.
4. **A table builder that ties a foreign key to its index and a table to its lock.** DDL is free text today: 805 `create table if not exists`, 691 interpolated `references` and 1,640 index statements. Run Squawk on staged migrations in the hook.
5. **Let CI own machine-dependent baselines.** A CI job writes the server sizes and proposes the new numbers, so agents stop committing guesses.

## 2. Hands and eyes

### What an agent can observe today

| Evidence                 | Size                                                                                        | Needs a stack |
| ------------------------ | ------------------------------------------------------------------------------------------- | ------------- |
| Golden SQL               | 217 files in `packages/better-supabase/tests/sql/__golden__`                                | No            |
| Integration suites       | 266 files; the global setup fails loudly when the database is unreachable                   | Yes           |
| pgTAP                    | 359 files in `supabase/tests/database`                                                      | Yes           |
| Validation projects      | 13 under `tests/validation-*`                                                               | Some          |
| Browser flows            | 43 Playwright specs in `apps/examples/nextjs/tests`, with contracts in `instant-nav.rig.md` | Yes           |
| Benchmarks and baselines | 14 bench files and 13 baseline or budget files                                              | Some          |

This is a strong base. The gaps are in reaching it.

### Cold start, measured

| Step                        | Result                                                                      |
| --------------------------- | --------------------------------------------------------------------------- |
| Fresh container             | No `node_modules`; every command fails until `pnpm install` (19 s)          |
| `pnpm supabase:start`       | Fails: `failed to read signing keys: ENOENT ... supabase/signing_keys.json` |
| `pnpm supabase:signing-key` | Fails: `Cannot find module ... packages/better-supabase/dist/cli/bin.js`    |
| `pnpm build:packages`       | Passes in 8 s                                                               |
| Signing key, then start     | Passes in 29 s and writes `.env.development.local`                          |
| One integration file        | Passes in 10 s                                                              |

`AGENTS.md` lists `pnpm supabase:start` alone. `CONTRIBUTING.md:29` names the signing key, and nothing names the build. The fix is in the script, not in prose: `scripts/supabase-start.ts` should build the CLI when `dist` is missing and create the key when the file is missing.

### Where agents are blind

- **Browser flows on pull requests.** No pull request workflow runs the 43 specs. The nightly `example-db-time.yml` runs two.
- **Concurrent transactions.** No pgTAP file exercises two sessions, and the outbox and claim fixes (`2c6b631fa8`, `344f900d3b`) were races.
- **Option combinations.** Each golden renders two fixed configurations, while `schemas/config-v1.json` describes about 10,000 lines of options.
- **Local URLs in cloud sessions.** `.agents/rules/local-dev-portless-agent-browser.mdc` says to open pages only through the Portless hosts and never a `localhost` port. Cloud sessions run with `PORTLESS=0`, so those hosts do not exist there and the port is the only address.

### One verification path: SQL blocks

SQL blocks are the highest-churn subsystem (`fix(sql)` 97, `fix(blocks)` 75, 280 block folders). The parts of a proof exist but sit in four places with no shared entry point: for the outbox block they are `tests/sql/__golden__/outbox.sql`, `supabase/tests/database/outbox_xid_stamp.test.sql`, `tests/integration/outbox.integration.test.ts` and the doctor.

Proposed: one command, `pnpm block:prove <block>`, that

1. starts the stack if it is down, with the prerequisites above;
2. renders the block for the default options and for any `--options <file>`;
3. applies the SQL to a scratch copy of the template database;
4. runs that block's pgTAP files, its integration file and the doctor on the rendered SQL;
5. writes one folder with the golden diff, the TAP output, the doctor report as JSON and the query plan of each policy.

The entry-point map should be data, not prose. `docs/agents/entity-matrix.md` is 160 KB and generated by `pnpm catalog`. The same script can write a JSON map from block to source file, golden, pgTAP files, integration file, example route and docs page, and `block:prove` reads it. A block with no pgTAP file is already tracked by `scripts/pgtap-allowlist.json`, which only shrinks.

### Evidence by kind of change

| Change           | Convincing evidence                                                                   |
| ---------------- | ------------------------------------------------------------------------------------- |
| SQL block        | Golden diff, TAP output, doctor JSON and policy query plans from `block:prove`        |
| Doctor rule      | The rule's findings on the fixture corpus and on one adopter schema, before and after |
| CLI command      | A recorded run against `tests/validation-new-app`, with the help snapshot diff        |
| Types            | The type matrix and the instantiation counts from `pnpm typecheck:perf`               |
| Example app page | The Playwright spec for that area, with its trace and a screenshot                    |
| Performance      | The bench output next to its baseline, measured on the CI machine                     |

## 3. Property tests and formal models

No property-based test exists: `fast-check` has no hit in any manifest, and no test calls `fc.assert`. The best targets, in order:

1. **Keyset pagination (property tests).** `src/core/keyset.ts` (81 lines), `cursor.ts` (129) and `paginate.ts` (90) are small and pure. Properties: pages partition the sorted set with no repeat and no skip, also with nulls and mixed directions; decoding an encoded cursor returns the same value over a stated domain; a cursor bound to one sort is rejected under another; garbage input never throws.
2. **SQL emitters over generated options (property tests).** `src/sql` has 474 fixes. For any valid option set: every created table has row level security and a revoke, every granted privilege has a policy, every definer function sets `search_path`, every foreign key has a leading index, and rendering is deterministic.
3. **Doctor scanners (metamorphic tests).** Findings must not change under parse and deparse, under statement reordering, or when a statement is wrapped in a `do` block. Three recent fixes (`67a69f2557`, `0f251286f8`, `4f5adbc468`) were exactly these.
4. **Outbox and claims (a small TLA+ or P model).** `src/sql/modules/outbox.ts` is 1,012 lines with 9 fixes. Invariants: no committed event is skipped by a consumer, order holds per consumer, and a claim has one owner.
5. **Approvals (Alloy or TLA+).** About 7,300 lines across the approval modules and 18 fixes. Invariants: every request reaches a decision, nobody approves their own request except at the top of the chain, and a suspended manager never decides.

One result of reading the code for properties: `permissionCatalog` in `src/auth/permission-bitset.ts` sorts with the JavaScript `<` operator, which compares UTF-16 code units, while the hook sorts `collate "C"`, which compares bytes. The two orders differ for characters outside the Basic Multilingual Plane, so the hash would differ for such a key. Permission keys are ASCII today, so this is latent. A round-trip property against Postgres finds this class of bug without anyone thinking of the input.

The state-machine block (2,263 lines, 8 fixes, no pgTAP file) declares its transitions as data. A script can render each machine as a statechart on its docs page, so a reviewer reads the behavior next to the golden SQL.

Skip the docs pages, the example apps and the framework adapters. `docs:drift`, `check:prose` and the type matrix cover them at lower cost.

## 4. Rules and skills

The prose is small and mostly checked: `AGENTS.md` is 15,969 bytes against a 16,000 byte limit in `scripts/check-agent-docs.ts`, and the 12 rule files total 30 KB.

### Duplicates of a mechanical check

These lines repeat what a tool already rejects, and can go:

- The `never` check on a `switch` (`typescript/switch-exhaustiveness-check`), the `SAFETY:` comment and the chained assertion ban (both `anti-slop` rules).
- Conventional Commits (commitlint in `lefthook.yml` and the title lint in `verify.yml`).
- "`pnpm check` before every push", stated three times, while `lefthook.yml` runs it on push.
- `minimumReleaseAge`, stated three times, while `pnpm-workspace.yaml` sets it.
- The writing rules that `scripts/check-prose.ts` enforces.

### Contradictions and stale lines

- CI scope has three versions: "on every pull request and on `main`" (`AGENTS.md`), "whole" (`docs/agents/commands.md`) and "the tests selected for the diff" (`.agents/rules/git-workflow.mdc`).
- `AGENTS.md` says `as unknown as T` is rejected outside tests. The lint rule is real, and 28 casts in the library source carry a disable.
- `AGENTS.md` asks for a finding count on every lint rule that is off. 37 of 205 `"off"` entries have none, and `.agents/rules/code-conventions.mdc` asks for it only when measured.
- `pnpm gen:config-schema` in `.agents/rules/also-update-library.mdc` is not a root script.
- `BlockEventMap`, `expectRequestStats` and `loadBrowserClient` in `docs/agents` name symbols that no longer exist.
- `AGENTS.md` lists three of the seven packages.
- 49 `turbo.json` files point their schema at 2.11.13 while the catalog pins 2.11.14.
- Fourteen ADRs with a superseded status sit in the active folder, and rows 1390 to 1394 of the index sit under the Archive heading.

### Rules to promote

| Prose rule                                               | Mechanical form                                                            | Current misses                                |
| -------------------------------------------------------- | -------------------------------------------------------------------------- | --------------------------------------------- |
| The ADR index gets a row per decision                    | Generate `docs/decisions/README.md` from each ADR's title, status and date | 694 commits edit it by hand; 5 rows misplaced |
| Lazy imports are listed in `lazy-imports.mdc`            | A JSON allowlist and a test                                                | 4 unlisted sites                              |
| The pre-release pins table                               | Generate it from `pnpm-workspace.yaml`                                     | 13 of the last 30 `AGENTS.md` commits edit it |
| Turbo schema matches the pinned version                  | A line in `check-agent-docs` or a script test                              | 49                                            |
| A lint rule that is off carries a reason and a count     | A script test over the 45 configs, or drop the count                       | 37                                            |
| `verify` matches the workflow lanes                      | A script test                                                              | 1 (`check:example-generated`)                 |
| Rule files and agent notes name real scripts and symbols | Extend `check-agent-docs` beyond `AGENTS.md` and `commands.md`             | 1 script, 4 symbols                           |

The ADR index is the largest single item. It is 234 KB with 831 rows, it is the second most changed file in the repository, and `docs/agents/blocks.md` documents the rebase conflict it causes.

### Ablation tests

For each rule, run the tasks five times with the rule and five times without, in fresh sessions, and compare the first-run result of `pnpm verify`, the count of the rule's own violations and the size of the diff. Keep the rule only if the difference is visible.

1. **The ReUI design text.** It is loaded twice (1,942 bytes in `AGENTS.md` and 1,948 bytes in the always-on `reui.mdc`), and `packages` holds no `.tsx` file. Tasks: add a `DbError` kind in `src/core`, add a doctor rule in `src/cli/doctor`, and restyle one page in `apps/examples/nextjs/src/features`. Expected result: no effect on the first two, so the rule should attach to `apps/**` only.
2. **`lazy-imports.mdc`.** It is 5,788 bytes, loads for every file under the library source and is already incomplete. Tasks: add an optional peer under `src/blocks/knowledge`, fix a bug in `src/core/result.ts`, add a CLI command.
3. **The "also update" tables.** Nine rows have a failing check and nine are prose only. Tasks: add a public export, add a CLI flag, bump a dependency. If the checked rows behave the same without the prose, delete them and keep only the unchecked rows.

## 5. One loop to trust

### A narrow autonomous lane: doctor rules

The doctor is a good first lane. It is bounded (one folder), deterministic (SQL in, findings out), the largest fix hotspot outside the SQL emitters (153 commits), and its failures arrive as data: a finding in an adopter's CI or a code scanning comment that gets the same reply every time.

1. **Intake.** A doctor finding that an adopter records as accepted, or a code scanning comment dismissed with a repeated reason, becomes an issue with the SQL that triggered it. A consuming app is the first source, because the doctor is the job that fails most often in its CI.
2. **Reproduce.** The agent adds the SQL as a fixture pair, one that must fire and one that must not, and shows the wrong result.
3. **Fix with evidence.** The pull request carries the rule's findings on the fixture corpus and on the adopter's schema, before and after, plus the metamorphic tests from section 3.
4. **Release and check.** The changeset ships the fix. The next adopter bump must remove the accepted finding, and the issue closes on that removal, not on the merge.

Start with triage only: for two weeks the agent reproduces and classifies, and a person merges. Widen the lane when the reproductions hold.

### The loop above the loop

A weekly script reads the last week of `fix` commits and failed CI jobs and prints the categories of section 1 with their counts. Every category that appears twice gets one of four outcomes, in this order of preference: delete the example agents copied, change the API so the mistake cannot be written, add a check to `pnpm check`, or extend `block:prove`. A new line in `AGENTS.md` is the last resort and has to say why none of the four fits.

## Shortlist

Ordered by effect against effort.

1. **Make `pnpm supabase:start` prepare itself** (build the CLI, create the signing key). Small. Removes three cold-start failures for every new session and worktree.
2. **Add `pnpm regen`, and run the path-selected `--check` gates in `scripts/check-changed.ts`.** Medium. Targets 56 of 400 recent fixes and the most common CI failure.
3. **Generate `CLIENT_FUNCTIONS`, the error code files and the ADR index.** Medium. Removes three hand-kept lists and the 234 KB read.
4. **Add `fast-check` with keyset, permission bitset and emitter properties.** Medium. First generated inputs in the repository, on code with more than 470 fixes behind it.
5. **Build `pnpm block:prove` with the generated block map.** Larger. Gives every SQL change one command and one evidence folder.

## Reconciliation (20 December 2026)

Reconciled against `origin/main` at `76c3246c68`:

- **Shipped (all five shortlist items):**
  1. `pnpm supabase:start` now calls `prepareLocalStack()` (`scripts/supabase-prepare.ts`) to build the CLI and create the signing key when missing.
  2. `pnpm regen` (`scripts/regen.ts`, `scripts/artifact-registry.ts`) and path-selected freshness checks, `squawk`, and `check-migration-order` run inside `scripts/check-changed.ts`.
  3. Generated lists replaced hand-kept ones: `CLIENT_FUNCTIONS` (`scripts/build-client-functions.ts`), `error-codes.generated.ts` (`scripts/build-error-codes.ts`), and `docs/decisions/README.md` (`scripts/build-adr-index.ts`).
  4. `fast-check` 4.11.0 ships as a library dev dependency with property tests for keyset, cursor, permission bitset, templates, SQL rendering, policies, and doctor metamorphic checks.
  5. `pnpm block:prove` (`scripts/block-prove.ts`) reads `docs/agents/block-map.generated.json` (`scripts/build-block-map.ts`), `recordGuard` and `loadRecord` are adopted across 300+ SQL files, and CI owns `next-build` baselines (`scripts/fetch-ci-baselines.ts`).
- **Remaining items addressed by the agent-ready codebase workstream:**
  - Shrinking root `AGENTS.md` authored text to 6,144 bytes, scoping `.agents/rules/reui.mdc` to `apps/**`, and stopping vendored skill `AGENTS.md` files from auto-loading on every session.
  - Resolving CI scope wording contradictions across `AGENTS.md`, `docs/agents/commands.md`, and `.agents/rules/git-workflow.mdc`.
  - Reconciling `check:example-generated` between root `package.json` `verify` and `.github/workflows/verify.yml`.
  - Adding `pnpm agent:check` planning, a suppression budget ratchet (`suppressions:check`), block-owned permission registry generation, SQL builder decomposition, `src/next/types.ts` consolidation, repeatable agent tasks (`scripts/agent-tasks/`), and a weekly correction loop (`scripts/report-corrections.ts`).
