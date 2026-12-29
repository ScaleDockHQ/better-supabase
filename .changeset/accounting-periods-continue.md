---
"better-supabase": minor
---

The accounting block keeps booking after year-end and after a period closes.

- The first document or reversal dated after the last accounting period opens the next fiscal year. Before, documents stayed drafts from the first day of the new year without a message, and voiding an invoice or reversing a payment failed with `ACCOUNTING_PERIOD_NOT_FOUND`.
- A document dated in a closed or locked period, or on or before the lock date, books on the first day after the lock date in the next open period. Before, its entry stayed a draft. The tax code and exchange rate still come from the document's date, and the tax report counts it in the period it books in. Set the `accounting` option `closedPeriods: "draft"` to keep the old behavior.
- A reversal that falls in a closed period books in the next open period instead of failing with `ACCOUNTING_PERIOD_CLOSED`.

Entries that are drafts already stay drafts. Open the fiscal year and post them, or call `postEntry`.

Run `better-supabase upgrade`, then generate and apply a migration.
