---
"better-supabase": minor
---

With accounting installed, `reversePayment` (`reverse_invoice_payment`) books the reversal as an `invoice_payment_reversal` source keyed by the reversal's ledger transaction id (the `reversalId` of `invoice.payment_reversed`), instead of reversing the payment's entry without a source. The entry mirrors the payment's entry, or the credit application's for a credit payment, links to it through `reverses` and marks it reversed, with the memo key `accounting.invoice_payment_reversal`. `accounting_post_source` accepts a document that names the entry it reverses (`reverses: { sourceType, sourceId }`): such an entry posts at once, books nothing when that source has no entry, and deletes the entry when it is still a draft.
