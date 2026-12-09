---
"better-supabase": patch
---

The columns a repository extension fills are optional on every generated Insert type, views included, and doctor names a committed type that still requires one.

- `gen` decides from the installed `updated-at`, `created-by` and `trash` blocks, not from the column metadata, that `createdAt`, `updatedAt`, `createdBy`, `updatedBy`, `impersonatedBy` and the soft delete column are optional on Insert. Before, gen made such a column optional only when it had a default, when `insertOptional` listed it or when the client stamped it, so an insertable view (no column defaults in the catalog), an actor column without a default and a table under `stamp: "trigger"` required it, while the extension refused the value at runtime unless the call passed `{ override: true }`. Passing a value now behaves the same on a table and a view: `create`, `upsert` and `update` refuse it with `invalid_request` unless the call passes `{ override: true }`.
- BS303 adds a finding, at the column's line, for each Insert column a stale generated module requires although an extension fills it.

Upgrade note: the refusal itself is not new. Since the first extension release the shared guard refuses a caller value for a filled column without `{ override: true }`, and it runs before the `stamp: "trigger"` early return. What was wrong is the type: Insert required the column when it had no default (views, actor columns without a default, tables under `stamp: "trigger"`), so every call the type accepted failed at runtime. To find affected calls, run `better-supabase doctor` before you regenerate and read the BS303 findings, then run `better-supabase gen`. The typecheck still passes, because the columns only become optional. Search the named repositories for `create`, `upsert` and `update` calls that pass the column, and drop the value or pass `{ override: true }` where it is meant. A `gen.tables.<table>.insertOptional` entry for such a column is no longer needed.
