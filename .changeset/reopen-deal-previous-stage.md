---
"better-supabase": minor
---

`reopen_deal` without a stage puts the deal back in the open stage it was last in, instead of always in the pipeline's first open stage. It still uses the first open stage when that stage is archived or the deal was never in an open stage. Pass `stageId` to choose a stage. Run `better-supabase upgrade` to update the function.
