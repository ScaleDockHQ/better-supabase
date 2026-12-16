---
"better-supabase": minor
---

`createDataExporter({ metadata: true })` describes the files of an export next to them: a DCAT catalog (`catalog.jsonld`), CSV on the Web metadata for CSV exports (`csv-metadata.json`) and a JSON Schema per NDJSON file. They hold the column types, the primary keys and the foreign keys. A title, publisher, license and descriptions can be added. It uses the new `data_export_columns` function, so run `better-supabase upgrade` and create a migration before you turn it on.
