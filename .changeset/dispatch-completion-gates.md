---
"better-supabase": minor
---

The dispatch block adds completion gates. `completionGateHooks` refuses moving a work order to `done` until its work type's required evidence is there (a number of photos, a submitted form or the customer's signature), with an `invalid_input` error that lists each missing piece. `missingCompletionEvidence` returns the same list for a checklist.
