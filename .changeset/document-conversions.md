---
"better-supabase": minor
---

The missing steps between documents are actions now. `invoices.fromOrder`, `invoices.fromContract` and `invoices.fromPurchaseOrder` draft an invoice or a bill for what is left to bill, `contracts.fromQuote` drafts a contract from an accepted quote, and `billableTime.logWorkOrder` and `billableTime.invoiceWorkOrder` turn a posted work order into time entries and an invoice. Each refuses more than its source has left, and voiding or deleting the draft gives it back. Automations can run `invoices.from_order` and `contracts.from_quote`, and the invoices block ships "Invoice each fulfilled order", turned off. They need `document-links`, except `fromOrder`.
