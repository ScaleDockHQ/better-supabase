# 1315: Keep `Payload` inference for repository results

- Status: accepted
- Date: 2026-12-08
- Summary: Repositories keep `Payload` inference; generated result types save too little to build

## Context

The plan proposed generated result types for repositories in place of
select-string inference. Its evidence was that inference costs 14,000 to
240,000 type instantiations per query on a large schema and fails with TS2589
near 32 embeds or 400 columns. Those numbers describe supabase-js select
strings (the `supabaseJs` case in `tests/types/perf/baseline.json`).
better-supabase repositories parse no strings: `list`, `get`, `page` and the
writes derive their result from the argument object through `Payload<M, T, A>`
in `src/ir/args.ts`, used by `Returned`, `ManyResult` and `PageOf` in
`src/core/repository-types.ts`. So the gain was unmeasured, and the plan asked
to build only if explicit types remove a failure a real project reaches, or save
a clear share of check time at 150 tables.

## Method

`tests/types/perf/result-types.ts` generates synthetic schemas of 40, 150 and
500 tables. Every table has 21 columns, a foreign key to `organizations` and a
`parent_id` to the table before it, so includes can chain to any depth and the
hub table can embed any number of relations. Two, four and six wide tables
have 100 to 400 columns. It runs `gen` and checks programs of repository calls
with TypeScript 7 (`tsc --extendedDiagnostics`) against two copies of the built
package:

- `payload`: the package as built.
- `explicit`: the same declarations with a `returns` key on `ReadOptions` that
  short-circuits `Payload`, and every call passes a hand-written interface for
  its result. The arguments are still checked; only the result is not computed.
  This is the upper bound of what any generated result type could save, and the
  interfaces are part of the checked program, as a generated file would be.

A separate program asserts that each hand-written interface equals the type
`Payload` computes, so both modes check the same results. Each kind of call is
checked in a program of 24 calls on 24 tables (fewer for wide tables, deep
chains and fan-outs); the cost per call is the instantiations above the program
with no calls. The `large` program holds the six common kinds over nearly every
table (192, 840 and 2,880 calls) and runs both modes in turn, 11 times each;
the other programs run 5 times. Check time and memory are medians. The editor numbers come from the TypeScript
6 language service on the 144 call program: the median of 7 requests, each after
an edit that starts a new program.

The machine is an Apple M5 Max with 18 cores and 64 GB. Other agents were
running builds and tests the whole time, with a load average of 29 to 38, so
check times carry noise of tens of milliseconds. Instantiation counts are exact.

## Results

Instantiations per call, `Payload` against the explicit upper bound. They do
not depend on the schema size, except for wide tables, whose mix differs per
size:

| Call                                                     | `Payload` | Explicit |
| -------------------------------------------------------- | --------: | -------: |
| `get` of a whole row                                     |       153 |      151 |
| `list` with a three-column `select`                      |       166 |      116 |
| `list` with `select` and two includes                    |       457 |      199 |
| `page` with `select`, an include and a count             |       398 |      211 |
| `list` with a three-level include                        |       586 |      189 |
| `create` with `select`                                   |       147 |      104 |
| `list` of a whole 400-column row (150 tables)            |       139 |      137 |
| `list` selecting 50 columns of a wide table (150 tables) |     1,885 |    1,194 |
| `list` selecting all columns of a wide table (150)       |     4,681 |    1,566 |
| 8-level include chain                                    |     1,425 |      379 |
| 16-level include chain                                   |     2,505 |      493 |
| 32 embeds in one read                                    |     4,200 |    1,768 |
| 64 embeds in one read                                    |     7,528 |    2,952 |

Growth: `Payload` adds about 135 instantiations per include level (explicit
14), about 104 per sibling embed (explicit 37) and about 8 per selected column
(explicit 1). A whole row costs the same in both modes, because `Row<M, T>` is
already a named type.

Whole programs, TypeScript 7, median check time:

| Tables | Calls | Instantiations `Payload` | Explicit | Check `Payload` | Explicit | Memory |
| -----: | ----: | -----------------------: | -------: | --------------: | -------: | -----: |
|     40 |   192 |                   46,199 |   19,878 |         0.035 s |  0.029 s |  58 MB |
|    150 |   840 |                  191,299 |   77,066 |         0.239 s |  0.198 s | 110 MB |
|    500 | 2,880 |                  648,199 |  257,206 |         1.542 s |  1.497 s | 272 MB |

The schema alone (the program with no calls) checks in 0.009 s, 0.028 s and
0.105 s. A first run of the same programs under the same load gave 0.294 s
against 0.259 s at 150 tables and 2.48 s against 2.09 s at 500, so the time
difference moves by as much as it measures. Memory differs by under 3 percent,
and is higher in explicit mode because of the interfaces.

Editor latency, TypeScript 6 language service, milliseconds:

| Tables | Diagnostics after an edit | Completions in `select` | Hover on a result |
| -----: | ------------------------: | ----------------------: | ----------------: |
|     40 |            110 against 75 |           16 against 15 |     18 against 16 |
|    150 |           182 against 113 |           25 against 23 |     28 against 25 |
|    500 |           244 against 220 |           44 against 61 |     50 against 83 |

The editor rows at 500 tables, where explicit is slower for completions and
hovers, show how much the load moved single requests.

Failures: no shape hits TS2589 in either mode. A whole 400-column row, a select
of all 400 columns, and 32, 64, 128, 256 and 400 embeds in one read all check.
An include chain checks up to 24 levels and fails at 26 with TS2321 ("Excessive
stack depth comparing types ... and `ListParams`") in both modes, at every
size. The failure is in checking the argument against `IncludeArg`, which a
generated result type does not touch.

## Decision

Keep `Payload` inference as the only way repositories type their results, and
do not generate result types. Explicit types remove no failure: the one limit
found, 24 include levels, comes from argument checking and stays the same. At
150 tables they save about 0.05 ms of check time per call (41 ms on 840 calls,
which is within the noise of a second run), on a program that holds nothing but
repository calls. In a project, where the rest of the code dominates the check,
that is a few percent at most. The saving per call is largest for deep includes
and for selects of hundreds of columns, which are rare. In the editor,
completions inside `select` and hovers do not change; diagnostics of a file with
144 calls drop by about 0.5 ms per call. ADR 1261 reached the same view for read
sets: a generated name would copy a type the compiler already infers, and it
would need regenerating with every query change.

`tests/types/perf/bench.ts` gains a `results` case: the program of
`resultsProgram` in `tests/types/perf/result-queries.ts` on the 150-table
schema, with the six common call kinds, a select of all 400 columns, a 16-level
and a 24-level include and 64 embeds. It fails on more than 10 percent growth
in instantiations or types, as the other cases do, and on any compiler error,
so a change that lowers the include depth limit fails the bench.

## Alternatives considered

- An additive `returns` option or type parameter with generated
  `<Table>Result` helpers. The measurement above is that design, and its upper
  bound saves too little. It would also add a second source of truth that can
  drift from the query, and an explicit type argument on `list` disables the
  inference of the argument object, so it would have to be a key such as
  `returns`.
- Replacing `Payload` with a generated results map keyed by table and query.
  It would change `Repository`, `Returned`, `ManyResult`, `PageOf` and
  `AnyModels` and every generated file for a gain smaller than the additive
  form's, which already removes the whole result computation.
- Raising the include depth limit. No real query needs 24 levels, and the cost
  sits in TypeScript's comparison depth for nested object types.

## Consequences

Nothing changes for apps. The `results` gate keeps the cost of the common read
kinds and the 24-level limit from regressing. Revisit if a real project reports
TS2589 or TS2321 on a repository call it needs, if the cost of a common call
grows past about 1,000 instantiations, or if `pnpm --filter
@better-supabase/types-perf measure:result-types` shows the explicit form
saving more than 10 percent of a 150-table program on a quiet machine.
