---
"better-supabase": minor
---

The rentals block bills a rental every day, week or month through the invoices block: set `billingInterval` on the rate or the rental, and `bill` (or the hourly `bill_due_rentals` job) drafts an invoice for the elapsed periods, prorated by day, while closing the rental bills only the remainder. `periods` lists what was billed, the `rental.invoiced` event follows each invoice, and `before_rental_bill` and `after_rental_bill` hooks run around it. Without the invoices block a rental bills on close as before. Run `better-supabase upgrade` to move the block to version 2.
