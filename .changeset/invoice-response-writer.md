---
"better-supabase": minor
---

An app can answer a received e-invoice. `invoices.respondToEInvoice({ organizationId, invoiceId, channel, answer })` sends a Peppol Invoice Response through the channel's new optional `respond` method, which `econnectChannel` has, and `toInvoiceResponse` writes the UBL document. The delivery log keeps the last code as `responseCode` and records `invoice.e_invoice_responded`, so a buyer's "under query" or "paid" is no longer lost. `applyInvoiceResponse` now records `AB`, `IP` and `UQ`, and treats a message level response as a delivery instead of an approval. Run `better-supabase upgrade` and a migration for the new column and the function `record_e_invoice_response` before you deploy.
