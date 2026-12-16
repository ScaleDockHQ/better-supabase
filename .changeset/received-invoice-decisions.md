---
"better-supabase": patch
---

Only a person can approve or reject a received e-invoice. `set_e_invoice_delivery_state` let an agent or an OAuth client that acts for a user move one to `approved` or `rejected`; it now refuses with `ACTOR_APPROVAL_FORBIDDEN`, as `acceptEInvoice` does. A job that uses the service role still can. `acceptEInvoice` issues the bill and approves its document in one transaction through the new function `accept_e_invoice`, so a failure no longer leaves one without the other. `invoices` goes to version 7: run `better-supabase upgrade` and create a migration.
