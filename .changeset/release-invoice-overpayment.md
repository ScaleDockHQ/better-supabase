---
"better-supabase": minor
---

`invoices.releaseOverpayment` (SQL `release_invoice_overpayment`) moves what a sales invoice was overpaid, for example after a credit note, to the party's credit, so it can pay a new invoice. The payments stay on the original invoice and a provider refund still finds them. `reversePayment` undoes a release while the party still has the credit.
