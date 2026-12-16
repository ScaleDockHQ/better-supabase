---
"better-supabase": minor
---

`db diff` plans with `@supabase/pg-delta` 1.0.0-alpha.66 and `@supabase/pg-topo` 1.0.0-alpha.10. Changing the type of a column that a generated column reads no longer fails, schema files may use PostgreSQL 18 syntax such as virtual generated columns, and doctor BS722 leaves repeated `create schema if not exists` and `create extension if not exists` statements to pg-topo, so it now reports two that differ. The `@supabase/config` peer accepts 2.x next to 1.14. Doctor BS124 is retired: from Storage 1.106.5 `storage.foldername` is a SQL function that Postgres inlines. Remove a suppression for BS124.
