---
"better-supabase": patch
---

`createNext` attaches a configured `durableCache.store` mutation listener immediately instead of waiting for the first durable read, matching `createNextActions`. Repository writes in processes that only write (such as API routes) now expire durable cache tags before any read opens the store.
