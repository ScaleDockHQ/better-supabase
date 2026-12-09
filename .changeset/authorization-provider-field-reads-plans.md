---
"better-supabase": minor
---

The authorization provider contract (still `apiVersion: 1`) gets four optional entries; a provider without them behaves as before and the rendered SQL does not change.

- `fieldWrites` and `fieldViews` describe per-field enforcement. `fieldWrites` names the tables whose writes the provider guards per column (`42501`, hint `field-not-writable`), which blocks read through `ctx.fieldWrites(table)` to skip their own duplicate column guards. `fieldViews` names a table's masked read view and, with `fieldsColumn`, the column that carries the caller's decisions. The new `providerReads()` plugin reads such a table through its view and returns each row with `fields`, a `RowFields` map of `{ read, write }` per column.
- `readLogged` names the `security definer` function that reads a logged table and writes one audit row per record. `providerReads()` sends those reads through it with `rpc()` (a POST), passing the key, the primary keys and the new `context.purpose`, and refuses a read that names no primary key. A `subjects` record type on the same table no longer also logs the read with `auditReads`.
- `functions.tenantsWithPlan` is a template for the tenants on a plan (`{plan}`, `{scope}`). `@bsb access` tags take `plan=<name>` and render the same gate in the policies, and an entity surface can declare `plan`, which `entityPlanHooks()` from `better-supabase/blocks` enforces by hiding the entity's methods with `not_found`.

`testAuthorizationProvider` checks the new entries, and `config-v1.json` lists them.
