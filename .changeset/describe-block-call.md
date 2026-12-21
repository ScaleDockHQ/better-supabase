---
"better-supabase": minor
---

`describeBlockCall({ build, fn, run })` from `better-supabase/blocks` returns the SQL call a block method makes, as `{ schema, fn, args }` with the arguments in wire form, without calling the database or Storage. The method must make exactly one call, to `fn`. The block's own code builds the arguments, so an app function can call the block function with them and make its own writes in the same transaction, for example a quote update together with the discounts the app keeps beside it. `args` is typed per function from its SQL signature through the new `BlockFunctionArguments` type, and the names and arguments of the functions the clients call are now documented as public API under semver.
