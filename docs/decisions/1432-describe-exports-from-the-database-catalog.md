# 1432: Describe exports from the database catalog

- Status: accepted
- Date: 2026-12-15
- Summary: The exporter reads the types and keys of an export from Postgres and writes DCAT, CSVW and JSON Schema files next to the data, without database comments

## Context

The exporter wrote bare NDJSON and CSV files. A receiving service had to guess
the types, the keys and the relations between the files.

The generated entity schemas know the types, but only of the tables an app
generated them for. An export also holds the tables of every installed module
and, with `autoTables`, tables that were added later.

## Decision

`data_export_columns` reads the columns, the primary key and the foreign keys of
a running export's tables from the Postgres catalog. It takes the same list of
tables and omitted columns as the export itself, so the description can't name a
column the export left out. Only the service role can call it, and the exporter
calls it only when `metadata` is set.

Each format gets the standard that describes it: CSV gets CSV on the Web, NDJSON
gets one JSON Schema per file, and both get a DCAT catalog. One option turns all
of them on, because a schema for the other format would describe nothing.

The CSV metadata is one table group, `csv-metadata.json`. In CSV on the Web a
foreign key may only point to a table in the same group, so one file per table
could not hold the relations.

Database comments are not exported. They are written for developers and can name
internal systems or customers. The app adds what a customer may read through
`describe`.

A text column is never marked `required` in CSV metadata, because an empty text
and a null are the same empty cell there.

## Consequences

JSON Schema has no word for keys between documents, so they are in `x-primaryKey`
and `x-foreignKeys`, which validators ignore.

A record export stores its rows as JSON and has no tables to read, so its
metadata has names without types.
