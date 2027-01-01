---
"better-supabase": patch
---

`handOverToCollection` returns one id per invoice. `hand_over_to_collection` added the amounts of each invoice as a separate row, so the client also returned the text `undefined` once per invoice. Run `better-supabase sync` to get the corrected function.
