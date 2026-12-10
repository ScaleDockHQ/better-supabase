---
"better-supabase": patch
---

`setup_accounting` now gives every organization an account that plays `suspense` and a journal of every type, keeping the accounts, roles and journals it has. Invoice payments and sales in books with a partial chart post the unmapped lines to suspense instead of failing. The accounting data step adds the same to organizations that set up accounting earlier; run `better-supabase upgrade` and `better-supabase add --adopt` to write it into a migration.
