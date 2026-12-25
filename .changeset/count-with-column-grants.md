---
"better-supabase": patch
---

`count`, the total of a later cursor page and the check behind a `stale` error select the primary key (or the first readable column of a view) instead of `*`. They failed with `42501` for a role that may read only some columns of the table. An `update` with an empty patch and `returning: false` had the same fault.
