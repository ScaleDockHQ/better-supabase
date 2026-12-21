---
"better-supabase": patch
---

The billing block now replaces a tenant's Stripe customer that Stripe no longer has (deleted, from another account or test mode, or seed data) when checkout, the portal, `updateCustomer` or the tax id methods hit `No such customer`, and tries the call once more. The new `replace_billing_customer` function swaps the stored id only while it still holds the missing one, so racing requests share one customer; run `better-supabase upgrade` to add it.
