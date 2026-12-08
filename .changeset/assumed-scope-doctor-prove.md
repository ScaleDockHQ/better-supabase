---
"better-supabase": patch
---

`database.sql.assumed` now reaches the rest of `db diff` and `doctor`, and `db diff --prove` no longer exits when it clones the stack.

- Strict coverage no longer stops a scoped `db diff` on operators, text search objects or statistics objects that all lie in an assumed schema. The warning still shows, and one such object outside the assumed schemas still stops the diff.
- `doctor` skips the assumed schemas where it skips the platform's: BS721 accepts a schema file that uses their objects, BS376 and BS377 leave them out of the migration coverage, and BS236 no longer offers to validate their constraints.
- `db diff --prove` kept a connection to the stack's database that the clone ends, and the process exited on it. It now carries on, with or without a scope.
