---
"better-supabase": minor
---

Billing can offer a multi-year contract with a discount cap per party, and record partner commission from `invoice.paid` and `credit_note.created`. Set `blocks.billing.options.contracts` and, when partners are installed, `partnerCommission`. Both stay off until set. Amounts are minor units plus a currency.
