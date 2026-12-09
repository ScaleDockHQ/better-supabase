---
"better-supabase": patch
---

The BS427 doctor probe is faster: it tries each block and record type entry once, renders again only the modules a removal changes, and no longer keeps every trial's module text in memory. On a project with about 100 entries the probe finishes in about 7 seconds instead of about 23.
