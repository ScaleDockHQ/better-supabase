---
"better-supabase": patch
---

Session memo, the authorization version cache, and the signed URL cache now ignore a load that an eviction overtook, so a stale value is not stored after the cache was cleared.
