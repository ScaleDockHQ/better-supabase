---
"better-supabase": minor
---

Search ranks an exact title first, then a title that starts with the query, then word matches, then typo matches. `search_normalize` is about twice as fast, with the same results, so indexes on it stay valid. The catalog's `createProduct`, `updateProduct` and `upsert_product` now write and clear `manufacturer`, `model` and `taxCode`, which only the product import wrote before.

`search_normalize` is now PL/pgSQL, and a schema diff plans its change as a drop and a create. Indexes on it depend on the function, so keep only the `create or replace` in the generated migration.
