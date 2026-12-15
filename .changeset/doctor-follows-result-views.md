---
"better-supabase": patch
---

The doctor rules BS634 and BS635 treat a variable bound to `withBetterResult(db, ...)`, or to a wrapper named `with...Result` such as `withDomainResult`, as the database client, so reads in a loop and waterfalls through such a view are no longer missed.
