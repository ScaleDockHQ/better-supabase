---
"better-supabase": minor
---

Improve SQL, MCP, HTTP, CLI and type-checking performance across blocks and runtime entries:

- `imports`: add keyset-paginated `export_import_hashes_page`, batch issue resolution for touched rows, avoid per-item savepoint subtransactions on the happy path of `import_upsert_batch`, use a `jsonb` key map in dry runs, and add an `include_details` flag to `get_import_run`.
- `rate-limit`, `search`, `queue`, `usage` and tenant schemas: defer JWT and header parsing past early exits in `check_request`, deduplicate `check_rate_limits` in O(N), batch authorization checks in `search`, add missing browse, queue, window and leading tenant indexes, and deduplicate overlapping tenant `SELECT` policies.
- `better-supabase/mcp`: build `rowResult` with one `JSON.stringify` call and slice truncated cursor pages in memory using attached page cursors instead of issuing a second query.
- `better-supabase/edge` and `better-supabase/next`: cache the matched edge route per request and skip parsing query parameters in `typedRoute` when no query schema is configured.
- CLI, `better-supabase/create/lite`, `gen` and types: decouple `--help` metadata from full command loading for `gen` and `doctor`, lazy-load SQL templates in `designDataApi`, strip pure dead bare imports from `dist/`, add `gen.descriptions` to omit `COMMENT ON` prose from generated metadata, and short-circuit conditional types on invalid table or relation keys.
