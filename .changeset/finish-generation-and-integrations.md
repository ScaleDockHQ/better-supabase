---
"better-supabase": minor
---

Commit all selected `better-supabase gen` artifact tasks (`types`, `sql`, `powersync`, `spec` and `seed`) together with `.better-supabase/gen-manifest.json` in one atomic `FilePlan` commit with rollback on failure, keeping local `env` writes separate.

Wire formatted SQL output and structured `pg-delta` layout (`database.sql.layout: "structured"`) into `gen`, `upgrade --layout <flat|structured>`, `init`, `--check`, `--dry-run` and `--plan`, wrapping long generated expressions at their source and converting owned SQL files atomically after previewing collisions and hand-edited files.

Require the pinned `pg-delta` renderer for non-empty `db diff --prove` proofs instead of falling back to joined action SQL, roll back newly created multi-file migration segments if a later write fails, enable strict schema DML detection, and emit distinct `invalid_routine_body` and `routine_body_not_validated` diagnostics across text and JSON output.

Propagate live, snapshot and metadata provenance into generator `apiVersion: 3` runs across main-thread, worker and cached paths; propagate domain array `elementNotNull` and `elementBounds` into generated validators; declare explicit response projections on entity OpenAPI components (`contractOutputSchema`, `incidentOutputSchema`) instead of inferring them from write inputs.

Pass `--project-ref` into Supabase config override loading across `doctor` and `snapshot`, apply the configured Postgres grammar consistently in SQL formatting and doctor priming, and add opt-in in-memory Storage support (`storage: true | LiteStackStorageOptions`) to `liteStack`.

Fix `vercelScheduler` to unwrap `@vercel/schedules` `SchedulePayload` responses via `.json()`, map `@vercel/connect/mcp` `TypeError` validation failures (such as out-of-range `ttlMs`) to `invalid_request` in `connectEvents`, and fix `vercelSandboxes` module detection for the real `@vercel/sandbox` `Sandbox` class constructor.
