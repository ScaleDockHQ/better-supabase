---
"better-supabase": patch
---

Four invoice fixes, so the invoices block behaves the way a bookkeeper expects:

- An invoice issued with nothing to pay, such as a final invoice its deposits cover, is now `paid` at once and records `invoice.paid`. Before, it stayed `issued` and no payment could settle it.
- A credit note that covers part of an unpaid invoice now leaves it `issued` with a lower balance. Before, it moved the invoice to `partially_paid` although nothing was paid.
- `runDunning()` now raises an invoice one level a run and waits the gap between two levels after the earlier reminder. Before, an invoice already past several levels jumped to the highest one, so the first reminder was never sent.
- `toUbl` now accepts an invoice whose stored tax rounds once per VAT category and rate, as EN 16931 counts it (BR-CO-17), and states that rounding. Before, it refused such an invoice because it only counted the tax per line.

Run `better-supabase upgrade` to rewrite the invoices module, then generate a migration.
