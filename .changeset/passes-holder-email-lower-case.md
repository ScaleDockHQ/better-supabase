---
"better-supabase": minor
---

`passes.holder_email` only takes lower case addresses.

**Breaking.** `issue_pass` already stored them in lower case. Code that writes the table itself must do the same. Run `better-supabase upgrade` for `passes`, which lowercases the stored addresses and adds the check.
