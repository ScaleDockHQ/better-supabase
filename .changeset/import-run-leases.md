---
"better-supabase": minor
---

Import runs end cleanly when their worker dies, chunks of a later wave wait without failing, and a run can close its staging.

- With `imports.options.chunks.staleAfter`, maintenance now ends only a run whose lease ran out and that showed no start, heartbeat or chunk activity for that long, so a live heartbeat or a long lease keeps a run alive. The ended run gets an `IMPORT_RUN_STALE` issue row and the side effects of a cancel (a dry run's chunks, issues and key map are removed). The new `chunks.onStale: "fail"` fails the run instead and records `import.failed`; the default stays `"cancel"`. `import_chunk_maintenance` also returns `failed`.
- `chunks.process` (`process_import_chunk`) answers `{ status: "waiting" }` for a chunk whose earlier wave is still open and, with the queue block, queues it again with a 10-second delay, so waiting no longer spends a queue attempt and no longer fails the run on the last one. It answers `skipped` for a chunk of a run that is no longer running, instead of failing with `IMPORT_RUN_NOT_RUNNING`.
- `chunks.closeStaging(runId)` (`close_import_staging`) marks that every chunk is stored: `chunks.store` then refuses with `IMPORT_STAGING_CLOSED`. With `chunks.requireClosedStaging: true`, `runs.finish` refuses with `IMPORT_STAGING_OPEN` until staging closed. `chunks.progress` returns `stagingClosed`, and the run JSON returns `stagingClosedAt`.

What a consumer on the current API changes: nothing is required. Code that switches over `ImportChunkOutcome["status"]` exhaustively gets a type error for the new `"waiting"` value and should treat it like `"skipped"`. A run with `staleAfter` set that relied on a lease longer than `staleAfter` being ignored is no longer ended early.
