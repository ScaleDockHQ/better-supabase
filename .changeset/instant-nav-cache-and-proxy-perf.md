---
"better-supabase": minor
---

Add proxy refresh controls, optional lease-free Vercel Runtime Cache fills, and navigation caching fixes:

- Add `ProxyOptions.refresh` and widen `RefreshPolicy` to accept `"navigation"`, so `createProxy()` and `bsb.proxy()` can skip session cookie refreshes on prefetch requests (`refresh: "navigation"`), disable refreshes (`false`), or decide per request with a predicate.
- Allow `lease: false` in `VercelRuntimeCacheAdapterOptions` (`vercelRuntimeCacheAdapter(getCache, { lease: false })`) to skip Runtime Cache lock-entry round trips on durable cache misses while keeping in-process fill coalescing.
- Await durable cache tag expiry in `bsb.action()` and `invalidate()` before calling `refresh()`, and defer durable tag expiry through `waitUntil` when `refresh` is `false`.
- Check Next.js's active work unit in `bsb.durableCached()` and skip `cacheLife()` outside cache scopes instead of catching a thrown error on every non-cached call.
- Preserve the durable entry's `stale` flag in `bsb.currentUser()`'s durable memo so stale cached bootstrap rows do not seed `authzVersion`.
- Skip rewriting `x-middleware-request-*` headers in `proxyHandler` and `overrideRequestHeaders` when `before` already sets `x-middleware-override-headers` and no extra headers are forwarded.
