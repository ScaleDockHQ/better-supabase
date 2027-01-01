---
"better-supabase": patch
---

Purging an organization works again when the `payments` block is installed. `organization_credential_refs` read the text column `payment_accounts.credential_ref`, which holds a credential's name, as a jsonb ref and stopped with `42883 operator does not exist: text -> unknown`. It now reads only jsonb columns.
