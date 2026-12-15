# 0106: Plan migrations with pg-delta's library plan

- Status: accepted
- Date: 2026-10-25
- Summary: The CLI plans migrations with pg-delta's library plan: renames, hazards and data loss

## Context

`db schema declarative sync` runs pg-delta with renames off and reports no data loss. The CLI's
`db diff` copies the database with `pg_dump` (ADR 0059) to build a shadow.

## Decision

- The CLI loads `@supabase/pg-delta` (an optional peer that only the CLI loads, pinned near the
  Supabase CLI's bundled version) and uses its library plan: `renameCandidates` and
  `classifyPlanHazards`.
- Renames come from `-- bsb: rename` steps in the edit log or from a prompt over the candidates.
- A destructive action is blocked unless the user passes `--allow-data-loss`.
- `provisionCoLocatedShadow` replaces the `pg_dump` copy.
- The cloud deploy planner uses the same plan.

## Alternatives considered

- Keep shelling out to the Supabase CLI: no rename or hazard data.

## Consequences

The pin goes in "Pre-release pins" until pg-delta ships a stable release.

## Status note

`gatePlan` and `parseRenameHints` in `better-supabase/create` apply the rename and data loss rules
to any plan shaped like pg-delta's `Plan` (`actions[].dataLoss`, `renameCandidates`), so the CLI and
the cloud deploy planner share them. pg-delta 1.0.0-alpha.34 reports hazards on each action
(`dataLoss`, `rewriteRisk`, `lockClass`) and rename candidates on the plan itself; there are no
separate `renameCandidates` or `classifyPlanHazards` functions. ADR 0108 wires them into
`db diff`: the library plan, `--allow-data-loss`, `provisionCoLocatedShadow` in place of the
`pg_dump` copy, and the pin in "Pre-release pins" (1.0.0-alpha.60).
