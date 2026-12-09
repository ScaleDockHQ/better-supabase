---
"better-supabase": patch
---

Doctor's check for block entries that repeat a default (BS427) keeps the blocks it rendered first in memory and renders again only the blocks whose inputs a tried entry changes, and its trial renders no longer replace the project's cached renders. Each render also finds the indexes the policies rely on once instead of once per file. The output is unchanged.
