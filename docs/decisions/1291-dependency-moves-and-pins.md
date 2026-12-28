# 1291: Record dependency moves and pins in one living record

- Status: accepted (living record)
- Date: 2026-12-06
- Summary: Dependency moves, pins and time-boxed release age exclusions (living record)
- Absorbs: 0207, 0210, 0634, 1023, 1097, 1105, 1248, 1249
- Summarizes, still active: 1022, 1106, 1177, 1270, 1273

## Context

Thirteen ADRs between 0207 and 1273 record dependency bumps and pins: the AI
SDK set, the Workflow World, eve, the Supabase CLI, Next.js and one grouped
bump. Most of each file is bookkeeping that went stale with the next bump
(old pins, publish times, exclusion dates that have passed). A few paragraphs
in each hold a decision that still governs the code, and code comments, config
comments and docs cite those ADR numbers.

AGENTS.md already states the standing rules: invariant 14 (never bypass
`minimumReleaseAge`; pin the previous release when one is too new), the
"dependency bump" row of the also-update table (the catalog pin, "Pre-release
pins", the changeset or commit note, an ADR) and the "Pre-release pins" table.
A new ADR per bump repeats those rules and buries the lasting part.

This record replaces the eight that are only bookkeeping (0207, 0210, 0634,
1023, 1097, 1105, 1248 and 1249). They move to `docs/decisions/archive/` and
keep their numbers, so every citation still resolves. The other five (1022,
1106, 1177, 1270 and 1273) also decide a design, so they stay active and this
record only summarizes their pins. The Ledger below covers all thirteen.

## Decision

### Rules for a dependency move

- Every version in the default catalog of `pnpm-workspace.yaml` is an exact
  pin (`catalogMode: strict`, `saveExact: true`). The `peers` catalog holds
  ranges whose floor is the default catalog's pin and whose ceiling covers one
  major, or one minor for a 0.x package (ADR 0848). Pins that move together
  say so in a catalog comment.
- `minimumReleaseAge` is 1440 minutes and `trustPolicy` is `no-downgrade`.
  Invariant 14 holds: when a release is younger than the window, pin the
  previous one.
- A time-boxed exclusion is acceptable only with maintainer approval for that
  change. It names exact `package@version` entries (no wildcards, no change to
  `minimumReleaseAge` or `trustPolicyIgnoreAfter`), carries a comment with the
  date after which it can go and the ADR that approved it, and is deleted on
  that date. `minimumReleaseAgeExcludePrune` and `trustPolicyExcludePrune` drop
  entries nothing resolves any more. Overriding a transitive package to an
  older trusted release instead is rejected: it runs dependents against a
  version they do not pin, which no test covers (ADR 1022, ADR 1023).
- A pre-release pin gets a row in the AGENTS.md "Pre-release pins" table and
  moves to the stable release when it ships.
- A routine bump is described in its commit and its changeset. If it adds an
  exclusion or a lasting decision, it adds a row to this record. A new ADR is
  for a real decision only, such as a protocol choice or a new public API.

### Exclusions in force

`minimumReleaseAgeExclude` is empty. The three Supabase releases of
2026-12-16 (`@supabase/postgrest-typegen@0.11.0`,
`@supabase/mcp-server-supabase@0.22.0` and `@supabase/mcp-utils@0.12.0`) left
the list on 2026-12-18, after their dates.

The turbo 2.11.14 set left the list on its date, and the entries ADR 0210, ADR
1097, ADR 1105 and ADR 1248 granted are gone (ADR 1097 and ADR 1105 record the
removal on 2026-11-24).

`trustPolicyExclude` holds seventeen entries, all present in the lockfile:

| Entry                        | Justified by        | Remove after         |
| ---------------------------- | ------------------- | -------------------- |
| `@vercel/oidc@5.0.0`         | 1270                | 2026-12-25 20:49 UTC |
| `@vercel/functions@3.12.0`   | 1270                | 2026-12-27 19:05 UTC |
| `@vercel/cli-exec@1.1.0`     | 2026-12-18 approval | 2027-01-02 00:55 UTC |
| `@vercel/cli-auth@0.4.4`     | 2026-12-18 approval | 2027-01-06 15:40 UTC |
| `@vercel/cli-config@0.5.0`   | 2026-12-18 approval | 2027-01-06 15:40 UTC |
| `@vercel/oidc@5.0.2`         | 2026-12-18 approval | 2027-01-06 15:40 UTC |
| `@vercel/cli-exec@2.0.0`     | 2026-12-13 approval | 2027-01-10 01:11 UTC |
| `@vercel/detect-agent@2.0.0` | 2026-12-13 approval | 2027-01-10 01:12 UTC |
| `@vercel/cli-config@0.5.1`   | 2026-12-13 approval | 2027-01-10 01:12 UTC |
| `@vercel/passport@2.0.0`     | 2026-12-13 approval | 2027-01-10 01:13 UTC |
| `@vercel/oidc@6.0.0`         | 2026-12-13 approval | 2027-01-10 01:15 UTC |
| `@vercel/firewall@2.0.2`     | 2026-12-18 approval | 2027-01-15 19:58 UTC |
| `@vercel/cli-config@0.6.1`   | 2026-12-18 approval | 2027-01-15 19:59 UTC |
| `@vercel/functions@4.0.3`    | 2026-12-18 approval | 2027-01-15 20:00 UTC |
| `@vercel/cli-exec@2.0.2`     | 2026-12-18 approval | 2027-01-15 20:00 UTC |
| `@vercel/connect@3.0.3`      | 2026-12-18 approval | 2027-01-15 20:02 UTC |
| `@vercel/oidc@6.0.3`         | 2026-12-18 approval | 2027-01-15 20:03 UTC |

On 2026-12-18 the maintainer approved the Vercel releases the newest AI SDK,
World set and Vercel SDK pins need (ADR 1457, ADR 1458). Each entry was
checked by hand: it has the same npm trusted-publisher config as the release
before it, and none has provenance. `@vercel/cli-auth` is the exception. Its
trusted-publisher config changed at 0.3.2 (August 2026), when its provenance
stopped, and every release since uses the new config. `@vercel/functions@4.0.3`,
`@vercel/connect@3.0.3` and `@vercel/firewall@2.0.2` replace the 2026-12-13
entries for 4.0.0, 3.0.0 and 2.0.0. `@workflow/core` 5.13.0 still takes
`@vercel/functions` 3.12.0 through its `^3.11.4` range, so the ADR 1270 pair
stays until its date.

On 2026-12-13 the maintainer approved taking the Vercel majors of 2026-12-11
before the 30-day window trusts them. They ship without provenance, like the
releases ADR 1270 covers. `@vercel/connect@2.9.6`,
`@vercel/oidc@4.0.9` and `@vercel/cli-config@0.4.0` left the list:
`@vercel/connect` moved to 3.0.0 and the other two are past their dates.
`@vercel/kms` 1.0.0, `@vercel/sandbox` 5.3.1, `@vercel/drives` and
`@vercel/oidc-verify` install without an entry.

`ai` 7.1.10 (through `@ai-sdk/gateway` 4.0.172) and `@ai-sdk/harness` 2.0.2 pin
`@vercel/oidc` 6.0.3, which takes `@vercel/cli-exec` 2.0.2 and
`@vercel/cli-config` 0.6.1. `workflow` 5.13.0 (`@workflow/cli` 5.4.7 and
`@workflow/world-vercel` 5.13.0) pins `@vercel/oidc` 5.0.2, `@vercel/cli-auth`
0.4.4 and `@vercel/cli-config` 0.5.0, and `@vercel/oidc` 5.0.2 takes
`@vercel/cli-exec` 1.1.0.

The three ADR 1023 entries and the other ADR 1097 entries are gone. The
comment above the key still names ADR 1023, although none of its entries
remain.

### Lasting decisions

| Decision                                                                                                                                                                                                                                                                                                                                                                                                                               | From              |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| The AI SDK set (`ai`, `@ai-sdk/*`) shares one `@ai-sdk/provider-utils` and moves in lockstep. `@chat-adapter/catalog` is an optional peer loaded on first use and stays in the same minor family as `chat`.                                                                                                                                                                                                                            | 0207              |
| The Supabase World follows world-postgres's table shape and the `@workflow/world` contract. `packages/better-supabase/scripts/gen-workflow-ddl.ts` regenerates its DDL, and `assertWorldMigrations()` throws `MigrationDrift` at `start()`.                                                                                                                                                                                            | 0210              |
| supports-color 11 stays, forced to one copy by `overrides`. An ultracite `typescript/no-unsafe-enum-assignment` finding on a mapped-type index gets a line comment, not a rule change. Expo moves as one SDK set with one `expo-server`.                                                                                                                                                                                               | 0634              |
| eve's dynamic schedules live in the queue block: `queueScheduleProvider` stores each one as a queue block schedule on `eve_schedules`, and `queueDynamicSchedules` is the `run` of a minute schedule that fires them. It needs a scheduler that lists payloads (the drain scheduler).                                                                                                                                                  | 1022              |
| The World declares `queueAuthMode: "skip"` itself, because `createQueueHandler` checks every delivery's signature.                                                                                                                                                                                                                                                                                                                     | 1023              |
| The World's `@workflow/world` range ships as a stub manifest at `better-supabase/workflow-sdk/world/package.json`, so eve's startup check can compare Workflow lines.                                                                                                                                                                                                                                                                  | 1097              |
| The World sets `GRAPHILE_WORKER_SCHEMA` to `workflow` when it is unset, and the `workflow-sdk` module's `workflow.add_job` records only purge backstops. The `eve>solid-js` `allowedVersions` rule accepts Solid 1 for eve's unused `eve/solid` peer.                                                                                                                                                                                  | 1105              |
| The World mints spec 8 runs whatever `WORKFLOW_SPEC_VERSION` says and declares `maxConcurrency` and `inBandFence` off. A continuation starts at `attempt: 1`, and in `vercel-queue` mode it is sent without an idempotency key. Spec 9 waits until the queue serializes a run's orchestrator messages.                                                                                                                                 | 1106              |
| One module, `src/cli/supabase-config.ts`, reads the Supabase CLI config in TOML, JSON or JSONC, and every command and doctor check goes through it.                                                                                                                                                                                                                                                                                    | 1177              |
| The World declares `rateLimits` and `rateEventsInBatch` off until it supports spec 10. Peer floors rise to the pin and keep their ceilings.                                                                                                                                                                                                                                                                                            | 1248              |
| `SUPABASE_CLI_FLOOR` is 3.6.0 (`src/cli/exec.ts`), the first CLI with `declarative sync --exit-code`, `[experimental.stack] enabled` and a `test db` that waits for a silent file. Doctor (BS710) reports an older CLI and suggests `SUPABASE_CLI_TESTED`. Code for older CLIs is gone, and BS717 names the old stack setting, because the library no longer reads it. ADR 1249 set the floor to 3.3.0 before.                         | 1249, this record |
| `supabaseSubscriptions` relays eve channel subscriptions from the outbox through a consumer named `eve-subscriptions`, without importing eve. `sessionHistory` returns parts by default.                                                                                                                                                                                                                                               | 1270              |
| `.github/workflows/next-latest.yml` builds the example and runs the Next.js tests every night against the newest stable Next.js past `minimumReleaseAge` (`scripts/next-latest.ts`). The private `next/dist` imports stay, and the peer range stays `>=16.4.6 <17`.                                                                                                                                                                    | 1273              |
| The World set (`workflow`, `eve`, which bundles its own core and world, `@workflow/world`, `world-postgres`, `world-testing`, `vitest`) moves as one. A world-postgres migration that alters a column the module's DDL already creates differently needs an upgrade step first; 0034 alters none (ADR 1458). The World declares `consumedThrough`, `locks` and `lockTicks` off with `rateLimits`.                                      | 1458, this record |
| TypeScript 7.1 is the toolchain, and `oxlint-tsgolint` moves with it. The `ts70` catalog keeps TypeScript 7.0.2, the first stable 7, for `tests/types/ts-7`, the 7.0 leg of `pnpm typecheck:declarations` and the `ts7` column of the type benchmark, so the published types stay checked on 7.0 while the repo runs 7.1. `tests/types/ts-6` keeps 6.0.3 and the `typescript` peer stays `>=5.0.0`. ADR 0097's `ts71` catalog is gone. | this record       |
| The library's property tests use `fast-check`, a dev dependency of `packages/better-supabase` only, so no runtime entry or published manifest gains a dependency. Every property runs through `tests/fixtures/property.ts` with one fixed seed and a fixed run count, so CI repeats the local run and a failure replays.                                                                                                               | this record       |

### Current pins of the tracked lines

Checked against `pnpm-workspace.yaml` and the source on 2026-12-21; the Supabase CLI line on
2026-12-16.

| Line                 | Catalog pin                                                                                            | Peer range or floor                                               |
| -------------------- | ------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------- |
| eve                  | 1.29.0                                                                                                 | `>=1.29.0 <2`                                                     |
| `workflow`           | 5.13.1                                                                                                 | `>=5.13.1 <6`                                                     |
| `@workflow/world`    | 5.5.2 (`WORKFLOW_WORLD_PROTOCOL` 5.5.2)                                                                | `>=5.5.2 <5.6`                                                    |
| `@workflow/*` (rest) | world-postgres 5.8.1, world-testing 5.1.18, vitest 5.0.27                                              | world-postgres `>=5.8.1 <5.9`                                     |
| `ai`                 | 7.1.10                                                                                                 | `>=7.1.10 <8`                                                     |
| `@ai-sdk/*`          | anthropic 4.0.123, harness 2.0.2, mcp 2.0.117, react 4.0.206, sandbox-vercel 1.0.214, workflow 2.0.132 | floors at the pins (harness 2 needs the set), next major excluded |
| Supabase CLI         | `supabase` 3.6.0 (`SUPABASE_CLI_TESTED` 3.6.0)                                                         | floor 3.6.0                                                       |
| Next.js              | `next`, `@next/env`, `@next/playwright` 16.5.3                                                         | `>=16.4.6 <17`                                                    |
| TypeScript           | `typescript` 7.1.2, `oxlint-tsgolint` 7.1.2000; `ts70` catalog 7.0.2, `ts6` catalog 6.0.3              | `>=5.0.0`                                                         |
| ultracite            | 8.3.2                                                                                                  | none                                                              |
| supports-color       | 11.0.0, one copy by override                                                                           | none                                                              |
| Expo                 | `expo` 58.1.1, `expo-router` 58.0.34, `expo-server` 58.1.1, `react-native` 0.88.2                      | `expo-server >=58.1.0 <59`                                        |

## Ledger

| ADR                                                                                   | Date       | Move                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | Status                                                         |
| ------------------------------------------------------------------------------------- | ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------- |
| [0207](archive/0207-ai-sdk-set-bump-and-catalog-peer.md)                              | 2026-11-03 | AI SDK set to `ai` 7.0.159; `@workflow/vitest` and the `@chat-adapter/catalog` optional peer added                                                                                                                                                                                                                                                                                                                                                                                                                       | done                                                           |
| [0210](archive/0210-workflow-world-5-1.md)                                            | 2026-11-03 | World to `@workflow/world-postgres` 5.1, protocol 5.1.0, with four release age exclusions                                                                                                                                                                                                                                                                                                                                                                                                                                | done; exclusions removed                                       |
| [0634](archive/0634-keep-supports-color-ultracite-and-expo-upgrades.md)               | 2026-11-10 | supports-color 11, ultracite 8.1.1 and Expo SDK 58 kept together                                                                                                                                                                                                                                                                                                                                                                                                                                                         | done; the attw override removed by ADR 0686                    |
| [1022](1022-move-eve-to-1-0-and-store-dynamic-schedules-in-the-queue-block.md)        | 2026-11-14 | eve 1.0.0-rc.0; dynamic schedules stored in the queue block                                                                                                                                                                                                                                                                                                                                                                                                                                                              | done                                                           |
| [1023](archive/1023-move-to-workflow-5-5-and-eve-rc-13-with-trust-exclusions.md)      | 2026-11-14 | Workflow 5.5, eve 1.0.0-rc.13, protocol 5.2.0, with six trust exclusions                                                                                                                                                                                                                                                                                                                                                                                                                                                 | done; exclusions removed                                       |
| [1097](archive/1097-move-to-eve-1-2-and-workflow-5-7-with-time-boxed-exclusions.md)   | 2026-11-20 | eve 1.2.0, Workflow 5.7, protocol 5.3.0, with release age and trust exclusions                                                                                                                                                                                                                                                                                                                                                                                                                                           | done; release age exclusions removed, two trust entries remain |
| [1105](archive/1105-move-to-eve-1-3-and-workflow-5-7-1-with-time-boxed-exclusions.md) | 2026-11-21 | eve 1.3.0, Workflow 5.7.1, world-postgres 5.4.1 purge backstops, with release age exclusions                                                                                                                                                                                                                                                                                                                                                                                                                             | done; exclusions removed                                       |
| [1106](1106-pin-the-workflow-world-to-spec-8-and-start-continuations-fresh.md)        | 2026-11-21 | World mints spec 8, continuations start fresh, capabilities off                                                                                                                                                                                                                                                                                                                                                                                                                                                          | in force                                                       |
| [1177](1177-supabase-cli-3-2-is-the-floor.md)                                         | 2026-11-22 | Supabase CLI floor 3.2.0; one module reads the config                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | floor superseded by 1249; config module in force               |
| [1248](archive/1248-move-to-workflow-5-8-and-world-postgres-5-5.md)                   | 2026-11-25 | Workflow 5.8, world-postgres 5.5, protocol 5.4.0, rate limits off, eve 1.5.0 with one release age exclusion                                                                                                                                                                                                                                                                                                                                                                                                              | done; exclusion removed                                        |
| [1249](archive/1249-supabase-cli-3-3-is-the-floor.md)                                 | 2026-11-25 | Supabase CLI floor 3.3.0, pin 3.4.0, `--stack` flag                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | floor and pin now 3.6.0                                        |
| [1270](1270-eve-1-6-and-outbox-subscriptions.md)                                      | 2026-11-29 | eve 1.6.0; subscriptions relayed from the outbox; trust exclusions                                                                                                                                                                                                                                                                                                                                                                                                                                                       | done; three trust entries remain                               |
| [1273](1273-move-to-next-16-5.md)                                                     | 2026-12-05 | Next.js 16.5.0; nightly job against the newest release                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | in force                                                       |
| this record                                                                           | 2026-12-06 | turbo and `eslint-plugin-turbo` 2.11.14, with eight release age exclusions until 2026-12-07 08:17 UTC                                                                                                                                                                                                                                                                                                                                                                                                                    | in force                                                       |
| this record                                                                           | 2026-12-14 | `fast-check` 4.11.0 added as a dev dependency of the library for property tests                                                                                                                                                                                                                                                                                                                                                                                                                                          | in force                                                       |
| this record                                                                           | 2026-12-15 | Supabase CLI pin 3.6.0; the fixture config uses `experimental.stack.enabled`, and the drift check `--exit-code`. The floor stayed 3.3.0 until the next day                                                                                                                                                                                                                                                                                                                                                               | done                                                           |
| this record                                                                           | 2026-12-16 | Supabase CLI floor 3.6.0. `@supabase/supabase-js` 2.120.1, `@supabase/config` 2.0.0, `@supabase/pg-delta` 1.0.0-alpha.66 and `@supabase/pg-topo` 1.0.0-alpha.10. The supabase-js peer stays `^2.120.0`, because no code needs 2.120.1. The `@supabase/config` peer covers two majors, `>=1.14.1 <3`, because 2.0.0 adds keys and removes no call. `@supabase/postgrest-typegen` 0.11.0 and `@supabase/mcp-server-supabase` 0.22.0, with the peer floors raised to both and three release-age exclusions until 2026-12-17 | in force                                                       |
| this record                                                                           | 2026-12-20 | TypeScript 7.1.2 and `oxlint-tsgolint` 7.1.2000 for the toolchain; the `ts71` catalog (7.1.0-beta) replaced by a `ts70` catalog that keeps 7.0.2 under test                                                                                                                                                                                                                                                                                                                                                              | in force                                                       |
| [1457](1457-durable-harness-agents-on-the-supabase-world.md)                          | 2026-12-18 | AI SDK set to `ai` 7.1.10 and `@ai-sdk/harness` 2.0.2; eve 1.16.0, chat 4.49.0, Next.js 16.5.3, turbo 2.11.17; three trust exclusions, approved 2026-12-18                                                                                                                                                                                                                                                                                                                                                               | in force                                                       |
| [1458](1458-move-the-supabase-world-to-world-postgres-5-8.md)                         | 2026-12-18 | World set to `workflow` 5.13.0, `@workflow/world` 5.5.1, world-postgres 5.8.0; eve 1.18.0; Vercel functions 4.0.3, connect 3.0.3, firewall 2.0.2; seven trust exclusions approved 2026-12-18                                                                                                                                                                                                                                                                                                                             | in force                                                       |
| this record                                                                           | 2026-12-21 | Align `@orpc/*` 2.0.0-beta.55, `eve` 1.21.0, `workflow` 5.13.1, `@workflow/world` 5.5.2, `@workflow/world-postgres` 5.8.1, `@workflow/vitest` 5.0.27, `@workflow/world-testing` 5.1.18, `react-native` 0.88.2 and `@react-native/metro-config` 0.88.2; raise optional peer floors for `@nestjs/common`, `@orpc/server`, `eve` and the Workflow packages; remove expired release-age exclusions and the unused `xcode>uuid` override                                                                                      | in force                                                       |
| this record                                                                           | 2026-12-28 | `eve` 1.29.0 and the optional peer floor `>=1.29.0 <2`. eve 1.30.0 (2026-12-28 16:02 UTC) was under `minimumReleaseAge`, so the pin is the release before it and has no exclude entry                                                                                                                                                                                                                                                                                                                                    |

## Alternatives considered

Keep one ADR per bump. Each new file repeats the AGENTS.md rules, and the
lasting decision is hard to find among stale pins.

Delete the absorbed ADRs. Code and config comments cite their numbers, so the
citations would break.

Record pins only in `pnpm-workspace.yaml` comments. Comments hold the current
state well, but they have no room for why a decision was made or for what an
old ADR number meant.

## Consequences

A reader who follows a citation to an archived ADR finds the full history
there and the current state here. This record must be edited with every move
that adds an exclusion or a lasting decision, and its pin table goes stale if
a bump forgets it; the catalog stays the source of truth. Delete each
`trustPolicyExclude` row above when its entry leaves `pnpm-workspace.yaml`.
