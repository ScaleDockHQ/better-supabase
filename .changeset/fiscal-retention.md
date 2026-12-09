---
"better-supabase": minor
---

`data-lifecycle` keeps fiscal rows. Modules declare `lifecycle.fiscal` on the tables that hold invoices, credit notes, payments, ledger and accounting entries and e-invoice deliveries, and each held row gets a `retain_until` in `fiscal_retained`: the end of its fiscal year (`options.fiscalYearEnd`, default December) plus 7 years, or 10 for an organization flagged with `set_fiscal_retention`. `erase_data_subject` blanks the personal columns of a person's held rows and deletes their unheld rows. `purge_organization` copies the held rows to `fiscal_archive` before it deletes the organization, and the purger's new `fiscalArchive` option writes them to Storage as NDJSON first. `createFiscalRetention` sets the flag, stamps rows, pages and exports the archive and deletes archived rows past their date. Run `better-supabase upgrade` and apply the migration it generates.
