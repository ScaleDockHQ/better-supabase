---
"better-supabase": minor
---

`bsb.kept()` is now `bsb.durableCached()`, because the old name said nothing about what it does: it caches a read in a store that outlives requests and deploys. This is a breaking rename with no alias.

| Old                                                         | New                                                                                 |
| ----------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `bsb.kept(fn, options)`                                     | `bsb.durableCached(fn, options)`                                                    |
| `createNext({ kept: { store, onSkip } })`                   | `createNext({ durableCache: { store, onSkip } })`                                   |
| `bsb.cached({ keep })`                                      | `bsb.cached({ durableReads })`                                                      |
| `bsb.bootstrap({ kept })`                                   | `bsb.bootstrap({ durable })`                                                        |
| `KeptStore`, `KeptLease`, `KEPT_LIMITS`                     | `DurableCacheStore`, `DurableCacheLease`, `DURABLE_CACHE_LIMITS`                    |
| `memoryKeptStore`, `postgresKeptStore`, `postgresKeptLease` | `memoryDurableCacheStore`, `postgresDurableCacheStore`, `postgresDurableCacheLease` |
| `KeptOptions`, `KeptFunction`, `KeepReadsOptions`           | `DurableCachedOptions`, `DurableCachedFunction`, `DurableReadsOptions`              |
| stats kind `"kept"`, `keptHits`                             | `"durable"`, `durableHits`                                                          |

Store keys now start with `durable:`, so entries written before the upgrade miss once and refill.
