---
"better-supabase": minor
---

The payments block keeps SEPA direct debit mandates per payer (`payment_mandates`) with the MndtId, signing day, FRST or RCUR sequence, revocation, the first online payment that captured it and a retry policy after a reversal (3 days and 3 attempts by default, then a payment request). The banking block gains `planBankMatch` and `autoMatch` for automatic booking with a confidence threshold, several invoices per payment and no booking on the amount alone, and `planVatSavings` for a VAT savings pot held in the ledger or marked for a transfer.
