---
"better-supabase": minor
---

`blockSet.plan(db, key, run)` and `planBlockCall(build, run)` return the SQL call a block method would make, as `{ schema, fn, args }` with the arguments in wire form, without calling the database. The block's own code builds the arguments, so an app function can call the block function with them and make its own writes in the same transaction, for example a quote update together with the discounts the app keeps beside it.
