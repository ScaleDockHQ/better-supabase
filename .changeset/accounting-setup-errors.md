---
"better-supabase": patch
---

The accounting block keeps the suspense account: `setAccountRole` refuses to unmap `suspense` and `archiveAccount` refuses the account that plays it, both with `ACCOUNTING_SUSPENSE_REQUIRED`. An exchange difference with no `fx_gain` or `fx_loss` account books to suspense. `ACCOUNTING_ROLE_UNMAPPED`, `ACCOUNTING_JOURNAL_NOT_FOUND`, `ACCOUNTING_FX_ACCOUNT_MISSING`, `ACCOUNTING_ACCOUNT_ROLE_MISSING` and `ACCOUNTING_SUSPENSE_REQUIRED` now raise SQLSTATE `BSCFG` and reach the app as a `configuration` error instead of `not_found`.
