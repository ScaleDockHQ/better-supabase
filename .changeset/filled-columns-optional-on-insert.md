---
"better-supabase": patch
---

The columns a repository extension fills are optional on every generated Insert type, views included, and doctor names a committed type that still requires one.

- `gen` decides from the installed `updated-at`, `created-by` and `trash` blocks, not from the column metadata, that `createdAt`, `updatedAt`, `createdBy`, `updatedBy`, `impersonatedBy` and the soft delete column are optional on Insert. Before, an insertable view, which reports no column defaults, and a table without defaults under `stamp: "trigger"` required them, while the extension refused the value at runtime unless the call passed `{ override: true }`. Passing a value now behaves the same on a table and a view: `create`, `upsert` and `update` refuse it with `invalid_request` unless the call passes `{ override: true }`.
- BS303 adds a finding, at the column's line, for each Insert column a stale generated module requires although an extension fills it.

Upgrade note: 0.103.0 did not change this. The extension's guard, the `stamp` option and the Insert rules are the same in 0.102.1 and 0.103.0, so the mismatch predates it and shows up once a view or a `stamp: "trigger"` table is written through its repository. To find affected calls, run `better-supabase doctor` before you regenerate and read the BS303 findings, then run `better-supabase gen`. The typecheck still passes, because the columns only become optional. Search the named repositories for `create`, `upsert` and `update` calls that pass the column, and drop the value or pass `{ override: true }` where it is meant.
