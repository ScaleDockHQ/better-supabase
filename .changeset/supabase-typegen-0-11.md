---
"better-supabase": minor
---

`@supabase/postgrest-typegen` 0.11.0 is the minimum. A function argument, function result, array or composite attribute typed as a domain now gets the domain's base type, and a column typed as a domain gets its CHECK bounds in the validators. A column whose comment has a line `@hasDefault` is optional on insert, in `gen`'s types and in `database.types.ts`. The introspection caches follow the installed typegen version, so raising it no longer serves old types. Breaking: run `pnpm add -D @supabase/postgrest-typegen@0.11.0` and, if you commit a snapshot, `better-supabase gen --save-snapshot`; a snapshot that records domains the old way is refused. `ExtrasDomain` no longer has `baseType` and `baseSchema`; read `base_type_id` in `generator.types`, or `domain` on a catalog column.
