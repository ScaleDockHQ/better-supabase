---
"better-supabase": patch
---

`gen` and `doctor` read each schema file and migration once per block SQL layout. `gen` also reuses that layout for realtime topics and block files.
