---
"better-supabase": patch
---

Blocks that check a record's subject, such as deals, invoices, contracts, hiring and messaging, now compare the organization in the tenant column's own type instead of as text. An index on the tenant column now serves the check, and a malformed organization id matches no record instead of raising an error. Run `better-supabase upgrade` and generate a migration to pick up the changed functions.
