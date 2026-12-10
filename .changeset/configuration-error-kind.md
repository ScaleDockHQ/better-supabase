---
"better-supabase": minor
---

Add the `configuration` error kind (status 409). `mapDbError` maps SQLSTATE `BSCFG`, which block functions raise when the tenant's setup can't serve a call, to it and keeps the hint, so an incomplete setup no longer reads as `not_found`. An exhaustive `createErrorMessages` map or `switch` over `DbErrorKind` needs a `configuration` case.
