---
"better-supabase": minor
---

**Breaking:** a critical observation alerts only once its result is reported.

`observation.critical_recorded` and the notification to the record's leads went out for a reading that its source had only `registered` or had `cancelled`. They now go out for `preliminary`, `final`, `amended` and `corrected` readings. `observation.recorded` and `observation.critical_recorded` carry the `status`.

`ingest_observations` stores the status with the insert instead of after it. An item that was ingested as `registered` and comes again with a result replaces the registration and alerts; before, it was skipped.
