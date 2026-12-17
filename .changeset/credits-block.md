---
"better-supabase": minor
---

A new `credits` block (`better-supabase/blocks/credits`) keeps a prepaid credit balance per organization. Plan allowances reset each period, top-up packs expire or not, and manual adjustments carry a reason; spending uses the grant that expires first. A rate card says what one unit of each usage meter costs, so any usage the `usage` block records pays in credits, and a shortfall is refused as `quota_exceeded` (429) unless `enforce` is off. `estimate` and `check` price a planned action, `balance` breaks the balance down by grant and by meter for the current period, `history` lists every change, and a low balance notifies the organization's admins once. The block emits `credit_grant.*`, `credit_transaction.consumed`, `credit_account.*`, `credit_rate.*` and `credit_allowance.*` events and posts to the ledger when that block is installed.
