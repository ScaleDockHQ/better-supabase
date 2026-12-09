# 1290: Keep performance baselines in one living record

- Status: accepted (living record)
- Date: 2026-12-06
- Absorbs: 0639, 0673, 0674, 0676, 0683, 0684, 0688, 0690, 0710, 0750, 0770,
  0790, 0800, 0925, 0940, 0952, 1103, 1269
- Summarizes, still active: 0581, 0591, 0632, 0685

## Context

The size and time baselines in `tests/bundle`, `tests/next-build` and
`tests/types/perf` fail a change that grows an entry, a route or a type count
past its slack. The next-build update script only lowers a number, so every
intended growth was a hand edit, and from ADR 0673 on each hand edit got its
own ADR with a table of before and after numbers. By 1269 there were twenty of
them. They record no choice between options: the cause is the feature that
merged, and the numbers are the measurement. They crowded the index, and code
and docs cite their numbers only to say where a figure came from.

The numbers belong in the baseline file and in the commit that changes it. The
policy that says when a number may move belongs in one place. The eighteen
absorbed ADRs stay readable in `archive/` under their own numbers; 0581, 0591,
0632 and 0685 also design the bench or record scale verdicts, so they stay
active and the ledger only summarizes them, and the ledger below says
what each one recorded, so a citation still resolves.

## Decision

A committed number is a ceiling (ADR 0639). The check fails when a measurement
grows past the slack around it. `update` rewrites a number only when the
measurement leaves that slack; a movement inside it keeps the number already in
the file, so two pull requests do not both rewrite the same line.

| File                                     | Measures                                                                                                                                                    | Check                                                      | Rewrite                                                                                                              |
| ---------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| `tests/bundle/baseline.json`             | The gzip closure of every subpath, the CLI startup entry (`better-supabase --version`) and the content mapper startup, with 5 percent or 256 bytes of slack | `pnpm size`                                                | `pnpm --filter @better-supabase/bundle run update`, which raises and lowers                                          |
| `tests/bundle/baseline-shipped.json`     | The min and gzip size of the app-shaped consumers (`CONSUMERS` in `bundle.test.ts`), with the same slack                                                    | `pnpm size`                                                | The same `update`                                                                                                    |
| `tests/next-build/baseline.json`         | The First Load JS of every route of the Next.js example (raw with 128 bytes of slack, gzip and brotli with 0.25 percent)                                    | `pnpm turbo run test --filter=@better-supabase/next-build` | `pnpm --filter @better-supabase/next-build run update`, which adds routes and lowers numbers; a raise is a hand edit |
| `tests/next-build/server-baseline.json`  | The raw bytes of every route's server chunks, with 512 bytes of slack                                                                                       | The same test                                              | The same `update`; a raise is a hand edit or a reset (empty the file and run `update`)                               |
| `tests/next-build/payload-baseline.json` | The raw and gzip size of four prerendered HTML and RSC payloads, with 1 percent of slack                                                                    | The same test                                              | The same `update`                                                                                                    |
| `tests/types/perf/baseline.json`         | Types, instantiations and check time per profile and compiler, `gen` and `upgrade` times and counts, and the `AsyncResult` runtime case                     | `pnpm typecheck:perf`                                      | `pnpm --filter @better-supabase/types-perf update`                                                                   |

`tests/next-build/scale-baseline.json` is not read by any test. The next-build
baselines change only from numbers CI measured (`docs/agents/archive/example-findings.md`),
because a local build differs from a CI build by a few hundred raw bytes.

A perf-sensitive change updates the bundle baseline (with the CLI startup
entry), the type baseline and the benchmark baselines, and puts the before and
after numbers in the commit (`AGENTS.md`). A raise goes in the commit message
with the before and after numbers and the cause. It gets no ADR. This record
changes only when the policy does: a new baseline file, a new slack or a new
rule for who may move a number. An accidental growth is fixed, not raised (ADR
1103). The size baselines are repo tooling and carry no changeset.

## Ledger

| ADR                                                                                     | Date       | Baseline                               | What changed and why                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------------------------------------------------------------- | ---------- | -------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [0581](0581-asyncresult-runtime-benchmark.md)                                           | (none)     | type bench, `runtime` case             | Added a case that times 20,000 `AsyncResult` chains against a bare promise chain, first baseline 0.32 against 0.09 microseconds (3.4 times), failing at twice the time or a ratio 1.5 times the baseline plus 0.5.                                                                                                                                        |
| [0591](0591-type-and-dev-loop-cost-of-0.58-measured-in-the-bench.md)                    | 2026-11-09 | type bench                             | Measured 0.57.0 against 0.58 (large app fixture 454,118 against 454,600 types with one checker) and made the server program, `upgrade` and `upgrade --check` gated cases, each `tsc` time the best of three.                                                                                                                                              |
| [0632](0632-type-bench-profile-near-real-app-size.md)                                   | 2026-11-10 | type bench, `real` profile             | Added a 1,200 table profile (126,289 types, 252,028 instantiations, 4.2 times under the ts7.1 mapper), which shows the mapper cost is per type and not quadratic.                                                                                                                                                                                         |
| [0639](archive/0639-keep-size-baselines-inside-their-slack.md)                          | 2026-11-10 | every size baseline                    | Made a committed number a ceiling that `update` rewrites only when the measurement leaves its slack, so noise no longer rewrites the files; this is the policy above.                                                                                                                                                                                     |
| [0673](archive/0673-next-build-baselines-after-orders-and-purchase-orders.md)           | 2026-11-11 | next-build first load and server raw   | Draft orders and purchase order numbers grew the shop order page from 1,302,027 to 1,304,977 raw bytes and 132 server routes by a median of 1,443 raw bytes.                                                                                                                                                                                              |
| [0674](archive/0674-next-build-baselines-after-list-extras.md)                          | 2026-11-11 | next-build first load and server raw   | The list extras of ADR 0672 grew the customers page by 976 raw bytes (to 1,350,613) and 155 server routes by 1,024 to 1,229 raw bytes.                                                                                                                                                                                                                    |
| [0676](archive/0676-next-build-baselines-after-lazy-relation-targets.md)                | 2026-11-11 | next-build first load and server       | The lazy relation target loader in the shared db runtime grew 113 routes by 836 to 951 raw bytes of first load and 166 server routes by about 835 raw bytes.                                                                                                                                                                                              |
| [0683](archive/0683-raise-server-baselines-after-the-0-58-issue-fixes.md)               | 2026-11-11 | next-build server                      | The 0.58 issue fixes in the shared runtime grew 171 server routes by up to 736 raw bytes.                                                                                                                                                                                                                                                                 |
| [0684](archive/0684-next-build-baselines-after-the-product-area-navigation.md)          | 2026-11-11 | next-build first load, server, payload | The collapsible navigation added a median 4,969 B gzip to every `(app)` route and the data grid took `/customers` from 429,088 to 501,402 B gzip, with the filter chips kept lazy.                                                                                                                                                                        |
| [0685](0685-record-the-example-scale-verdicts-and-reset-the-baselines.md)               | 2026-11-12 | next-build reset, scale verdicts       | Reset the next-build baselines from a production build (251 first load and 332 server routes, `/qualifications` +84,793 B gzip) and recorded the tier L and XL scale results, two new indexes and the route budgets.                                                                                                                                      |
| [0688](archive/0688-raise-the-server-baselines-after-five-more-blocks.md)               | 2026-11-12 | next-build server and first load       | Five more blocks and the Phase 10 pages grew 313 server routes by a median of 13,656 B gzip and each `(app)` route by 131 raw bytes.                                                                                                                                                                                                                      |
| [0690](archive/0690-raise-the-server-baselines-for-the-entity-declarations.md)          | 2026-11-12 | next-build server                      | The manifest entity declarations of ADR 0689 grew 346 server routes by a median of 3,807 B gzip, about 1 percent of a route.                                                                                                                                                                                                                              |
| [0710](archive/0710-raise-the-next-build-baselines-for-the-error-message-provider.md)   | 2026-11-13 | next-build first load and server       | The `ErrorMessagesProvider` of ADR 0709 added a median 1,028 B gzip to every `(app)` route and 19,365 B gzip to `/invite/[token]`, and every server route got 1,550 raw bytes.                                                                                                                                                                            |
| [0750](archive/0750-raise-the-server-baselines-for-the-list-surface.md)                 | 2026-11-13 | next-build server and bundle           | The list surface of nine blocks (ADR 0749) grew 346 server routes by a median of 3,745 raw bytes and eight block entries by about 2.5 KB gzip each.                                                                                                                                                                                                       |
| [0770](archive/0770-raise-the-bundle-and-server-baselines-for-the-g3-list-surface.md)   | 2026-11-14 | bundle and next-build server           | The G3 commerce list surface (ADR 0769) grew seven block entries by 2.5 to 3 KB gzip each and 264 server routes by about 3 KB raw.                                                                                                                                                                                                                        |
| [0790](archive/0790-raise-the-bundle-and-server-baselines-for-the-g5-list-surface.md)   | 2026-11-13 | bundle and next-build server           | The G5 list surface grew `./blocks/courses` from 47,822 to 50,425 B gzip, three more entries by a similar amount and 152 server routes.                                                                                                                                                                                                                   |
| [0800](archive/0800-raise-the-server-baselines-for-the-permission-declarations.md)      | 2026-11-13 | next-build server                      | The permission declarations of ADR 0799 grew 346 server routes by a median of 171 B gzip.                                                                                                                                                                                                                                                                 |
| [0925](archive/0925-raise-the-organizations-bundle-baseline-for-the-invitation-list.md) | 2026-11-14 | bundle                                 | The invitation list on `entityList` grew `./blocks/organizations` from 55,410 to 61,575 B gzip and `./blocks/saas` from 126,590 to 134,132.                                                                                                                                                                                                               |
| [0940](archive/0940-raise-the-bundle-baselines-for-the-g6-list-surface.md)              | 2026-11-14 | bundle, next-build, type bench         | The G6 list surface grew four block entries by about 3 KB gzip each, 273 server routes by 0.8 to 1.4 KB raw and the `ts71Mapper` program from 16,767 to 18,876 types.                                                                                                                                                                                     |
| [0952](archive/0952-raise-the-bundle-baselines-for-the-g7-list-surface.md)              | 2026-11-14 | bundle and next-build server           | The G7 list surface grew seven block entries and `./blocks/service` (89,903 to 95,375 B gzip) and 240 server routes by about 2.2 KB raw.                                                                                                                                                                                                                  |
| [1103](archive/1103-raise-the-bundle-baselines-for-the-eve-line.md)                     | 2026-11-20 | bundle and next-build                  | The eve work grew `./eve` from 79,805 to 99,117 B gzip, `./workflow-sdk/world` to 73,757 and `./blocks/knowledge` to 43,944, while an accidental `ai-sdk/chat` growth was fixed instead.                                                                                                                                                                  |
| [1269](archive/1269-next-build-baselines-for-the-project-page.md)                       | 2026-11-27 | next-build and bundle                  | The project page grew 50 routes by up to 396 raw bytes of first load, 402 server routes by 1,415 to 10,787 raw bytes and `./create` to 2,959,688 B gzip.                                                                                                                                                                                                  |
| this record                                                                             | 2026-12-06 | next-build first load and server       | The December grouped dependency bump grew 6 routes by up to 1,999 B gzip (0.35 percent at most) of first load, and 32 server routes by 779 to 50,450 raw bytes (the durable chat routes, about 1 percent, from `ai` 7.1).                                                                                                                                 |
| [1311](1311-fan-out-paces-database-broadcasts.md)                                       | 2026-12-08 | bundle and next-build first load       | The realtime join guard, presence byte cap and paced fan-out grew `./realtime` from 54,633 to 56,699 B gzip (main already measured 54,633 against a 52,204 baseline) and `./yjs` to 40,125 B gzip. Four routes that subscribe to topics (chat, documents, the kitchen board and the kitchen) grew by 2,763 raw bytes of first load, at most 1,005 B gzip. |
| this record                                                                             | 2026-12-09 | bundle                                 | The eight approval link hints grew the generated hint messages, and `./blocks/messages` from 31,928 to 33,588 B gzip.                                                                                                                                                                                                                                     |

## Alternatives considered

- Keep one ADR per raise. The index then grows with every feature that ships
  code, and the record repeats what the commit and the baseline file already
  hold.
- Delete the absorbed ADRs. Code, docs and other ADRs cite their numbers, so
  they move to `archive/` and keep them.
- Let the next-build update raise numbers. A raise would then need no review,
  and the check exists so that someone looks at each growth.

## Consequences

The active index loses eighteen bookkeeping rows, and a baseline raise costs one commit
message instead of a file. The history of a number lives in `git log` of its
baseline file, so a reviewer reads the commit, not an ADR. Revisit this record
when a baseline file is added or removed, when a slack changes, or when the
next-build update starts to raise numbers.
