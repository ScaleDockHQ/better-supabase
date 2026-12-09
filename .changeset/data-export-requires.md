---
"better-supabase": minor
---

`data-lifecycle.options.exportRequires` names a read permission per table for organization exports, as `{ "schema.table": "permission key" }`. An export leaves out each listed table whose key its requester does not hold in the organization, `claim_data_export` returns those tables as `skipped`, `data_export_rows` refuses them with `DATA_EXPORT_TABLE_FORBIDDEN`, and `createDataExporter` writes them to `{id}/skipped.json`. Each listed table must be one organization exports read; with `autoTables`, rendering fails on a table outside its schemas, one `exclude` leaves out or one the schema files don't create, so a typo can't leave a table unchecked.
