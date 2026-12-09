---
"better-supabase": patch
---

Every config example in the docs and the shipped skill now writes `blocks` as a list of block names and `{ block, name?, ... }` objects, the only form the config loader accepts.
