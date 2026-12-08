---
"better-supabase": minor
---

pg_jsonschema checks now embed draft-07 JSON Schema, because the extension ignores 2020-12 keywords such as `prefixItems`, `unevaluatedProperties` and `dependentRequired`. Before, a 2020-12 strict object or `dependentRequired` rule accepted invalid values and a Zod tuple rejected every value. A schema that needs a keyword draft-07 cannot express fails `gen` and `add` with the column and the keyword's path.

Breaking: the checks leave out `format`, which pg_jsonschema 0.3.3 asserts only for some formats and 0.3.4 for none. A `pattern` next to it keeps checking (Zod emits one for `z.email()`, `z.uuid()`, `z.iso.date()` and `z.iso.datetime()`). A format without a pattern, such as `z.url()`, is no longer checked by the database, and the generated migration lists it. Add a `pattern` where the database has to hold it. Rows written under the old checks may fail the new ones when the migration validates them.

Breaking: the forms block declares draft-07, and `email`, `url` and `date` fields carry a pattern from the new `FORM_FORMAT_PATTERNS` export. Run `better-supabase upgrade`: the forms module moves from version 2 to 3 and its step rewrites the stored version schemas that still declare 2020-12. Then generate and apply the migration as usual. `validateAnswers` reports a value that fails its format once instead of twice.

`blocks.housekeeping.options.authAuditLogRetention` (for example `"90 days"`, at least one day) lets the hourly `prune_auth_tables` job delete Supabase Auth audit log entries older than that. Unset, the audit log is kept as before.

`doctor --stats` asks `index_advisor` about the busiest `anon` and `authenticated` statements in `pg_stat_statements` when the `index_advisor` and `hypopg` extensions are installed (BS248). It runs as `authenticated` with `hypopg.use_real_oids = on`, falls back to the connecting role without RLS when index_advisor cannot run as `authenticated`, and stays silent when an extension or the statistics are missing.
