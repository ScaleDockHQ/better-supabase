---
"better-supabase": minor
---

With accounting installed, `applyPartyCredit` (`apply_party_credit`) books the applied credit as an `invoice_credit_application` source keyed by the credit payment's id: the party's receivable that holds the credit against the invoice's receivable, with the memo key `accounting.invoice_credit_application`. An import books nothing, like the other postings.
