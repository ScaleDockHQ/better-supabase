---
"better-supabase": patch
---

`setup_accounting` now gives every organization an account that plays `suspense` and a journal of every type, keeping the accounts, roles and journals it has and naming the new ones after the chart variant the organization's chart matches (`1900 Kruisposten` and `VK`, `IK`, `BNK`, `KAS`, `MEM` for `nl-rgs`, the generic English names otherwise). Invoice payments and sales in books with a partial chart post the unmapped lines to suspense instead of failing. The accounting data step adds the same to organizations that set up accounting earlier; run `better-supabase upgrade` and `better-supabase add --adopt` to write it into a migration.
