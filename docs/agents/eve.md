# eve on the Supabase World

Gap report for running eve 1.6.0 on the Supabase World and projecting its
sessions into the blocks. Read it before you change `src/eve`,
`src/workflow-sdk/world` or the `workflow-sdk` SQL module.

Status values: `done`, `partly`, `missing` and `unproven`. Unproven means only
a live run on Vercel can settle it; `scripts/eve-vercel-check.ts` collects the
numbers and the report records them once a maintainer runs it.

## Version line

| Package                      | Floor                                              | Passes `minimumReleaseAge` |
| ---------------------------- | -------------------------------------------------- | -------------------------- |
| `eve`                        | 1.29.0 (bundles a core that runs Workflow spec 11) | 2026-12-28 13:50 UTC       |
| `workflow`, `@workflow/core` | 5.13.1                                             | 2026-12-19 20:30 UTC       |
| `@workflow/world`            | 5.5.2                                              | 2026-12-19 20:30 UTC       |
| `@workflow/world-postgres`   | 5.8.1                                              | 2026-12-19 20:31 UTC       |

eve 1.1.0 bundles core 5.6.1 and world 5.2.2, so it is not the supported line.
eve checks only the major of the `@workflow/world` range. eve 1.17 and later
bundle a core that runs Workflow spec 11, which needs the 5.5 World line, so the
floor moves with the World set (ADR 1458). The bundled core still creates spec 8
runs on this World, which declares no `inBandFence`. eve 1.29.0 keeps that
core in `dist/vendor/_chunks`, where `tests/eve/eve.test.ts` reads its spec
range. eve 1.30.0 was released on 2026-12-28 16:02 UTC and passes
`minimumReleaseAge` a day later, so the pin is 1.29.0 and has no exclude entry.
Never lower `minimumReleaseAge` or add an exclude entry without a maintainer's
approval; read versions with `pnpm view` when you bump.

## Facts the code relies on

- eve does not retry or rerun hooks. A hook runs once per event.
- eve stamps `$eve.version` on every run, `$eve.stream_version` on every run
  (eve 1.6 reads it back) and `$eve.session` on handoff successors. No other
  run attribute names a tenant or a principal. The World stores attributes as
  eve wrote them.
- `WORKFLOW_ENCRYPTION_KEY` is read by none of the SDK packages. Keys come only
  from `World.getEncryptionKeyForRun`.
- Core's default stream flush interval is 0, not 10.
- On Vercel, eve's flow route has a Vercel Queues trigger and `pg_net` cannot
  reach it, so it needs the `vercel-queue` delivery mode.
- Migration 0031 adds `workflow.workflow_run_delivery_leases`. Migration 0032
  adds `workflow_runs.wake_pending`; upstream backfills existing rows with
  `true`, then sets the default to `false`.
- No structural type in `src/eve` breaks from eve 1.0.0-rc.13 to 1.6.0
  (stream version 27, approvals and the session reader are unchanged).
  `ScheduleProvider` and `ScheduleProviderContext` are unchanged. Dynamic
  schedules are exported from `eve/schedules`; `eve/experimental/schedules`
  still exports them.
- world-postgres 5.5.0 ends a zero-retention run by calling
  `<GRAPHILE_WORKER_SCHEMA>.add_job` inside the terminal transaction. The World
  sets the schema to `workflow`, where module version 9 and later record the call as a
  purge backstop instead of running Graphile Worker.
- world-postgres 5.5.0 adds `workflow.workflow_rate_limits` (migration 0033) and
  turns on `rateLimits`, which needs `inBandFence`. The World mints spec 8 runs
  (ADR 1106), so it turns `rateLimits` off and module version 10 only creates
  the empty table (ADR 1248).
- world-postgres 5.8.0 adds `workflow_runs.app_prefix`, the retention indexes
  and `workflow_swept_runs` (0035), `workflow_events.consumed_through` (0036)
  and the lock tables (0037), and turns on `consumedThrough` and `locks`. Both
  are fenced in-band writes, so the World turns them off with `rateLimits` and
  module version 11 only creates the columns and the empty tables (ADR 1458).
  0034 converts columns that the module's DDL already creates as
  `timestamp with time zone`, so the module needs no upgrade step for it.
- eve 1.18 gives a session retention 0 unless telemetry records inputs and
  outputs (`initial-entry.js`), so a built server (`eve start`) stamps
  `$retention: "0"` and the World deletes a session's history when it ends: a
  stream read after `/end` is cut mid-body or answers 410. `eve dev` keeps
  sessions in memory, so only built servers show it. The `tests/eve-world`
  agent sets `retention: "default"` unless `EVE_WORLD_RETENTION=0`.

## Part A: the World

| Item                              | Status                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | Where                                                    | Test                                                                         |
| --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------- | ---------------------------------------------------------------------------- |
| A1 Pins and migrations 0031, 0032 | done (ADR 1097): pins are 5.5.1 and 5.8.0 (ADR 1458), the module is at version 11 (6 adds the tables and the `wake_pending` backfill, 7 the projection, 8 the dispatcher headers and `vercel-queue`, ADR 1100; 9 the purge backstops; 10 `workflow_rate_limits`; 11 the world-postgres 5.8 columns, indexes and tables), and a stub manifest carries the range                                                                                                                                                                                                                                                                         | `src/workflow-sdk/world/types.ts`, `pnpm-workspace.yaml` | `tests/workflow-sdk/world/manifest.test.ts`                                  |
| A2 eve loads the World            | partly: default export and `createWorld()` exist; eve skips its major-version check for a subpath specifier; the Vercel build is unproven (the World is bundled with `pg` unless `better-supabase` is in `build.externalDependencies`)                                                                                                                                                                                                                                                                                                                                                                                                 | `src/workflow-sdk/world/index.ts`                        | `tests/workflow-sdk/world` ("shares one World per connection and namespace") |
| A3 eve's required capabilities    | done on the local stack: `tests/eve-world` runs eve on the World and passes start, tool call (every step at attempt 1), approval park and resume, compaction with handoff (hook retained), session end, queued input, steering, stream resume from an index, a parked hook across a restart, idle timeout, retention 0 and default, on a built server (`eve build`, then `eve start`), poll and transaction connection, and `pg_net` delivery, plus `$eve.stream_version` on a new run and one outbox subscription delivery; `vercel-queue` delivery cannot run locally and is unproven under eve                                      | `src/workflow-sdk/world/world.ts`                        | `tests/integration/workflow-world-conformance`, `workflow-world-eve`         |
| A4 Delivery                       | done for poll and `pg_net` under eve; `vercel-queue` mode is tested with a fake client only; no Vercel build was run                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | `src/workflow-sdk/world/`                                | `tests/workflow-sdk/world`                                                   |
| A5 Pooling and streams            | done: measured with `pnpm bench:eve-world` (200 tokens a turn, one token per 10 ms, median of 3): rows per 1,000 tokens 1,055 at every flush; statements per 1,000 tokens 3,311 at 0 ms, 2,582 at 20 ms, 1,717 at 50 ms, 1,617 at 100 ms; time to first event 20, 41, 71, 160 ms; reconnect from an index 2 ms. The default stays 20 ms, which keeps first-token latency near 40 ms; 50 ms saves a third of the statements for 30 ms more. Transaction mode still holds one idle `LISTEN` per process (session mode two) because `@workflow/world-postgres` opens it when the streamer is created; closing it needs an upstream change | `world.ts`, `polling.ts`                                 | `tests/workflow-sdk/world/polling.test.ts`, `workflow-world-eve`             |
| A6 Encryption                     | done: key ring with time-based selection, the key id stamped per run as `$bsb.key_id` (ring of two or more keys), documented rotation, the missing-key warning (seen under `eve start`), and a canary scan of every `workflow` table that finds nothing with a key and finds the canary without one; run attributes such as `$eve.title` are plain text                                                                                                                                                                                                                                                                                | `crypto.ts`, `world.ts`                                  | `tests/workflow-sdk/world/crypto.test.ts`                                    |
| A7 Run attribution                | partly: tenant and principal live in `eve_sessions` (`tests/eve/store.test.ts`); the sync sets `ai_runs.external_run_id` to the session's newest run id, which no unit test asserts                                                                                                                                                                                                                                                                                                                                                                                                                                                    | `src/eve/sessions.ts`                                    | `tests/eve/store.test.ts`                                                    |
| A8 Session upgrades               | done: `openSessions` lists the open sessions on another eve version and `endStrandedSessions` marks them `stranded` and cancels their runs with `cancelRuns` (dry run supported); not run against a real eve upgrade                                                                                                                                                                                                                                                                                                                                                                                                                   | `src/eve/upgrade.ts`, `src/workflow-sdk/runs.ts`         | `tests/eve/upgrade.test.ts`                                                  |
| A9 Retention                      | done: `purgeRuns` is tested; run retention `0` clears run data on completion (integration test) and a handoff still retains the hook until it expires; `purgeRuns({ skipUnprojected })` keeps runs the sync has not read; `purgeBackstops` and `workflow_purge_backstops()` finish the purge of a zero-retention run whose terminal purge failed (the World sweeps in poll mode, pg_cron every minute in the other modes)                                                                                                                                                                                                              | `maintenance.ts`                                         | `tests/workflow-sdk/world`                                                   |
| A10 `eve dev` with a custom World | changed: from eve 1.10 `eve dev` runs sessions in memory (vercel/eve#7355), so it writes no run to the World and no `.eve/.workflow-data`; a built server (`eve build`, then `eve start`) stores its runs in Postgres (`tests/eve-world/tests/lifecycle.test.ts`)                                                                                                                                                                                                                                                                                                                                                                      | none                                                     | none                                                                         |

## Part B: persistence

| Item                | Status                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | Where                 |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------- |
| B1 to B5 Projection | done (ADR 1098): `eve_sessions` and `eve_session_runs` in the `workflow-sdk` module (version 7), triggers that queue a debounced `eve_session_sync` job, `createSessionSync` (cursor, lease, keyed writes, steps, approvals, inputs, usage), wake-only `persistSessions`, `sweepSessions`, `sessionHistory`, `openSessions` and `endStrandedSessions`. Tests: `tests/eve/{sync,sessions,store,upgrade,history}.test.ts` and the live eve and workflow-sdk integration tests | `src/eve/sessions.ts` |

Design decision: `syncSession` reads through eve's public reader
(`sessions.attach` from `eve/server`) with `stream({ startIndex: cursor,
follow: false })`. Decoding `workflow_stream_chunks` directly would couple the
code to Workflow's framing and encryption and to eve's line format, and it
breaks on Vercel Workflow. The cost is that the sync job runs inside the eve
server process.

## Part C: blocks and SDKs

| Item              | Status                                                                                                                                                                                                                                                                                                          | Notes                                              |
| ----------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- |
| C1 Types          | done: no structural type breaks; dynamic schedule `scopes` and `validateExpression` are supported by the provider, and eve's own `scopes` option is not exercised by a live eve run                                                                                                                             | `src/eve/types.ts`                                 |
| C2 Chat sharing   | done: organization visibility, participants, a revocable live link (integration test) and a `modes` option with a check constraint                                                                                                                                                                              | `ai-chat`                                          |
| C3 Inbox on eve   | done (ADR 1099): `inboxConnectionWebhook`, `inboxHandoff`, `inboxRunAs` and `inboxReplies` (send or draft); `routeInbox` stays for Chat SDK apps; unproven against a live eve channel                                                                                                                           | `src/eve/inbox.ts`                                 |
| C4 TTL            | done: every `ttl_ms` is `bigint`; tests "sends a 30-day TTL as a plain number" and "stores thread state under a 30 day TTL"                                                                                                                                                                                     | chat-sdk state                                     |
| C5 Memory         | done: `supabaseMemory({ scopes })` and `importMemories`; named scopes are type-checked against eve 1.6.0 (`tests/eve/memory-scopes-types.test.ts`)                                                                                                                                                              | `src/eve` memory                                   |
| C6 Knowledge      | done: `pdfExtractor` and `docxExtractor` load the optional peers `unpdf` and `mammoth` (or take `load`), `createUrlSource` with `resync`, chunk `position`                                                                                                                                                      | knowledge block                                    |
| C7 Schedules      | done: `validateExpression`, scopes, failure notices, `aiScheduleDispatch` and `queueScheduleProvider({ mirror })`, which writes `ai_scheduled_tasks` and `ai_task_runs` under a `source` the dispatcher skips                                                                                                   | `src/eve/schedules.ts`, `dynamic-schedules.ts`     |
| C8 Approvals      | done: `strictestApproval(...policies)` combines policies and `permission` derives `scopes` (changeset `eve-strictest-approval`)                                                                                                                                                                                 | `src/eve/tools.ts`                                 |
| C9 Guide          | done: the guide is split into eleven pages (World and delivery modes, sign-in, tools, approvals, schedules, connections, memory, sessions, subscriptions, inbox)                                                                                                                                                | `apps/docs/content/docs/(docs)/(integrations)/eve` |
| C10 Custom skills | done: `supabaseSkillScopes` keys eve's experimental custom skills by tenant (personal, persona, channel, organization) and stores them through `supabaseDocumentBackend`; not run in a live eve session                                                                                                         | `src/eve/skills.ts`, `tests/eve/skills.test.ts`    |
| C11 Subscriptions | done: `supabaseSubscriptions` catalogs outbox types, narrows `onSubscribe` to the session tenant, re-checks read access on delivery and relays through `POST /subscriptions` (ADR 1270). A live eve session on the local stack is `tests/eve-world/tests/subscriptions.test.ts`; delivery on Vercel is unproven | `src/eve/subscriptions.ts`                         |
| C12 History parts | done: `sessionHistory` defaults to eve's parts shape (`include: "text"` keeps text), and `syncSession` projects `delivery.consumed` history and file parts and stores `ErrorInfo` on `usage.errorInfo` (ADR 1270)                                                                                               | `src/eve/history.ts`, `src/eve/sync.ts`            |

## Verification on Vercel

No Vercel deployment is available to the agents that work on this repository.
A maintainer runs `node scripts/eve-vercel-check.ts <deployment-url>` and
pastes the output here. Until then these stay unproven: the Vercel build with
and without `build.externalDependencies`, the private flow route, time to
first token, reconnect time and the comparison with Vercel Workflow. Enable
Vercel Queues on the project that hosts the eve service before the run.

## Manual steps for the maintainer

1. Enable Vercel Queues on the Vercel project that hosts the eve service, set
   `WORKFLOW_DELIVERY=vercel-queue`, deploy, then run
   `node scripts/eve-vercel-check.ts <deployment-url>` and paste the output
   under "Verification on Vercel". Run it with and without
   `build.externalDependencies: ["better-supabase"]` to settle A2.
2. Connect a live inbox channel (a connection with a real credential) and send a
   message in bot mode to settle C3.
3. Run the live checks no agent can: the AI Gateway, Vercel Sandbox mounts,
   Vercel Connect (`teamId`, `orgId`) and the Resend channel config.
4. After the dates in ADR 1270 (2026-12-12, 2026-12-25 and 2026-12-27),
   remove each `trustPolicyExclude` entry once `pnpm install` accepts that
   release on its own.

## What stays unproven

- `vercel-queue` delivery under real Vercel Queues (a fake client covers the
  World's side).
- The Vercel build, time to first token and reconnect time on Vercel.
- The live inbox channel and the live gateway, sandbox, connect and resend
  paths.
- Dynamic schedule `scopes` under eve's own resolution.
- Live channel-subscription delivery on Vercel. The local stack test inserts
  one outbox row and reads the message back; a Vercel deployment has not.
- Closing the idle `LISTEN` client in transaction mode (blocked upstream).
