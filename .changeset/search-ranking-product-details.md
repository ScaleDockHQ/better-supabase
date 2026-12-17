---
"better-supabase": minor
---

Search ranks an exact title first, then a title that starts with the query, then word matches, then typo matches. `search_normalize` is now inlined by the planner and about three times faster, with the same results, so indexes on it stay valid. The catalog's `createProduct`, `updateProduct` and `upsert_product` now write and clear `manufacturer`, `model` and `taxCode`, which only the product import wrote before.
