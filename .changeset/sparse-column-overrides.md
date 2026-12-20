---
"better-supabase": patch
---

TypeScript needs fewer type instantiations when you pass a generated `Database` with CHECK unions to `createClient`. Generated columns stay read-only even when a CHECK or JSON override narrows their type.
