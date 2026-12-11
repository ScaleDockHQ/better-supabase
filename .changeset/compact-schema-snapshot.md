---
"better-supabase": minor
---

`gen --save-snapshot` writes a compact snapshot: one line per function, column or table, and an empty `complete_statement` for each function, since it repeated `definition`. A snapshot of 3,600 functions shrinks from 55 MB to 29 MB, and older snapshots still read as before.
