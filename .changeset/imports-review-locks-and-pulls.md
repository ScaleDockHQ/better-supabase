---
"better-supabase": patch
---

Imports dry runs, pulls and the default count location hold up under concurrent workers.

- `process_import_dry_run` locks the run and its chunks for the whole call, refuses a run while a worker holds one of its chunks (`IMPORT_DRY_RUN_BUSY`), and records each chunk once.
- `finish_import_run` reads only the numeric entity counts of a plan, so a plan with `waves` finishes.
- The default count location is created or reactivated in one upsert, so two batches make one location; its code follows `upsert_location`'s rules.
- `claim_import_pull` takes leases of 1 to 3,600 seconds, `advance_import_pull` refuses a staged run of another source (`IMPORT_PULL_SOURCE_MISMATCH`), and the data export leaves out the pull's claim token.

Run `better-supabase upgrade`.
