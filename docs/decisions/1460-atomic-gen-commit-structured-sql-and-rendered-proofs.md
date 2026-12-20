# 1460: Publish gen tasks atomically, default new pg-delta projects to structured SQL, and require rendered proofs

- Status: accepted
- Date: 2026-12-20
- Summary: Commit all selected gen artifact tasks with manifest v2 together, default new pg-delta projects to formatted structured SQL with checked layout conversion, and require the pinned pg-delta renderer for non-empty migration proofs.

## Context

`better-supabase gen` previously ran `runGen` to completion before `sql`, `powersync`, `spec`, and `seed`, so a failure in a later task or manifest write left partial outputs on disk. Under `pg-delta`, generated block SQL wrote flat numbered files with long single-line expressions, and existing projects lacked a checked conversion path between flat and structured layouts. In `db diff --prove`, a missing renderer could fall back to joined action SQL or return `proved` without rendered replay, and multi-file migration writes could leave earlier segments behind when a later write failed.

## Decision

1. In `src/cli/commands/gen-tasks.ts`, `src/cli/gen/run.ts`, and `src/cli/gen/manifest.ts`, every selected artifact task (`types`, `sql`, `powersync`, `spec`, `seed`) stages proposed writes and removals first, lets downstream imports read staged outputs, preflights the combined plan for collisions and hand-edited files, and commits all files together with `.better-supabase/gen-manifest.json` (version 2) through one `FilePlan` commit with rollback on failure. Local `env` writes stay separate.
2. In `src/cli/sql/format.ts`, `src/cli/sql/layout-convert.ts`, and `src/sql/layout.ts`, generated SQL is formatted with the project's configured Postgres grammar (`db.major_version`, defaulting to 17) while wrapping long expressions at their source. New `pg-delta` projects default to `database.sql.layout: "structured"`, existing projects keep their layout until converted explicitly via `upgrade --layout <flat|structured>` (which previews owners, renames, grants, indexes and dependencies and refuses collisions or hand-edited files), and the `migrations` workflow retains ordered migration files.
3. In `src/cli/in-stack-diff.ts` and `src/cli/commands/db.ts`, non-empty `--prove` runs require the pinned `pg-delta` renderer and report an unsupported proof when unavailable rather than falling back to joined action SQL or returning `proved` without replay. Multi-file migration writes roll back newly created segments if a later write fails, strict schema DML detection (`strictDataStatements`) stays enabled, and routine-body diagnostics distinguish `invalid_routine_body` from `routine_body_not_validated` identically in text and JSON output.

## Alternatives considered

- **Per-task commits with best-effort cleanup.** Rejected because a late seed or manifest failure still breaks downstream imports or leaves orphaned generated files.
- **Silently rewriting existing flat SQL projects to structured layout on `upgrade`.** Rejected because unexpected path moves disrupt git history and hand-edited overlays; explicit `--layout` conversion with a dry-run preview keeps existing repositories stable.
- **Falling back to joined action SQL in `--prove`.** Rejected because joined action SQL omits transaction boundaries and segment ordering that the Supabase migration runner actually executes.

## Consequences

`gen`, `upgrade --layout`, and multi-file `db diff` either succeed cleanly or leave the workspace unchanged. Existing projects keep their current SQL layout until opted in, and `--prove` never over-claims convergence when rendered replay could not run. Any future task added to `gen` must return planned writes and removals rather than writing directly to disk.
