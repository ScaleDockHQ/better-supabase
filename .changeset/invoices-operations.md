---
"better-supabase": minor
---

The invoices block has operations. `better-supabase config operations` and `blockOperations(config)` return `invoices.issue`, `invoices.record_payment`, `invoices.reverse_payment`, `invoices.credit`, `invoices.void` and `invoices.write_off` when the block is installed, and `invoicesOperations()` from `better-supabase/operations` returns them on their own. Issuing, recording a payment and crediting check `invoices.write`; reversing a payment, voiding and writing off check `invoices.manage`. An `idempotencyKey` works when the operation context has `claims`.
