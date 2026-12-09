---
"better-supabase": patch
---

Functions of the banking, accounting, ledger, payroll-export and funding blocks that take a record's id now answer a caller who can't read that record's organization exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the write permission still gets the block's forbidden hint.

A caller without read access now gets these answers, with SQLSTATE `P0002`, where they used to get the block's forbidden hint with SQLSTATE `42501`:

- `BANK_ACCOUNT_NOT_FOUND`: `import_bank_statement`, `list_bank_statements`, `list_bank_transactions`, `bank_reconciliation_status`, `apply_bank_rules`. `BANK_TRANSACTION_NOT_FOUND`: `suggest_bank_matches`, `match_bank_transaction`, `unmatch_bank_transaction`, `ignore_bank_transaction`. `BANK_RULE_NOT_FOUND`: `delete_bank_rule`.
- `ACCOUNTING_ACCOUNT_NOT_FOUND`: `archive_accounting_account`. `ACCOUNTING_DIMENSION_NOT_FOUND`: `upsert_accounting_dimension_value`. `ACCOUNTING_JOURNAL_NOT_FOUND`: `upsert_accounting_entry`. `ACCOUNTING_ENTRY_NOT_FOUND`: `post_accounting_entry`, `reverse_accounting_entry`, `delete_accounting_entry`. `ACCOUNTING_PERIOD_NOT_FOUND`: `close_accounting_period`, `reopen_accounting_period`, `lock_accounting_period`, `unlock_accounting_period`.
- `LEDGER_TRANSACTION_NOT_FOUND`: `reverse_ledger_transaction`. `LEDGER_HOLD_NOT_FOUND`: `capture_ledger_hold`, `release_ledger_hold`. A caller sees a transaction with `ledger.read` or through an account of one of its entries, and a hold through its account, as the ledger's reads and policies already decide.
- `PAYROLL_RUN_NOT_FOUND`: `refresh_payroll_run`, `mark_payroll_run_exported`, `delete_payroll_run`.
- `FUNDING_AWARD_NOT_FOUND`: `end_funding_award`, `register_funding_delivery`. `FUNDING_CLAIM_NOT_FOUND`: `get_funding_claim`, `mark_funding_claim_sent`, `record_funding_claim_response`, `archive_funding_claim`, `restore_funding_claim`, `purge_funding_claim`, `invoice_funding_claim`.

`get_bank_transaction` now returns null for such a caller, as it does for a missing id. No option or signature changes.
