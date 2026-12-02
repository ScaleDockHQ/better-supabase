---
"better-supabase": minor
---

Invoices take an opt-in fixed tax per line (`columns.lines.fixedTax`). With it, a deposit invoice from a quote charges exactly the amount asked for, split over the quote's tax rates, and the final invoice deducts each deposit per rate with the taxable amount and tax it charged, less its credit notes, outside the document discount, so the final invoice and its deposits add up to the quote's total to the cent. A deduction that takes a rate below zero answers `INVOICE_DEPOSIT_EXCEEDS_RATE`, `{date}` names the deposit's issue date in the deduction description, and the tax block's `tax_compute_lines` and `computeDocumentTax` honour `fixedTax` and no longer zero a negative line.
