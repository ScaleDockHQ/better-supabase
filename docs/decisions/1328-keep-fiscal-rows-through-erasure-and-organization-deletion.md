# 1328: Keep fiscal rows through erasure and organization deletion

- Status: accepted
- Date: 2026-12-09
- Summary: Fiscal rows stay through erasure and organization deletion: a stored `retain_until`, anonymized personal columns and a fiscal archive

## Context

An organization that deletes itself, or a customer who asks to be erased, can
destroy invoices the organization must keep for 7 years (10 for real estate and
OSS supplies in the Netherlands), counted from the end of the fiscal year. The
`data-lifecycle` block had legal holds by retention kind, which stop a purge
entirely, and erase modes per table, which delete or blank rows. Neither keeps an
invoice while it removes everything else of an organization, and neither says
until when a row must stay. An authorization layer that wants to refuse a delete
before that date needs the date stored per row. better-supabase must not depend
on such a layer (invariant 15).

## Decision

A module declares `lifecycle.fiscal` on a table: the `from` date, the `when`
column that marks the row final, `subjects`, `personal` columns, `only` and
`parent`. `data-lifecycle` reads the declarations of the installed modules, as it
does for `lifecycle.erase`.

- `fiscal_retained` stores a `retain_until` per held row: the end of the fiscal
  year (`options.fiscalYearEnd`, default December) plus 7 years, or 10 when
  `fiscal_retention_settings.extended` is set for the organization. Stamping
  only extends it. It runs on demand (`stamp_fiscal_retention`), at an erasure
  and at a purge, not from triggers on the invoice tables.
- `erase_data_subject` blanks the `personal` columns of a person's held rows and
  deletes their unheld rows. An active legal hold on the `fiscal` kind freezes
  both.
- `purge_organization` copies the held rows to `fiscal_archive` as JSON with
  their `retain_until` before it deletes anything. The archive has no foreign key
  to the organization. The purger's `fiscalArchive` option writes an NDJSON file
  per table first, and a failed upload stops the purge.
- The archive is readable by the service role and by platform staff holding
  `deletePlatform`; `purge_fiscal_archive` deletes rows past their date.

## Alternatives considered

- A `fiscal` row in `legal_holds`: a hold blocks the whole purge
  (`ORGANIZATION_LEGAL_HOLD`) and has no per-row date, so the organization could
  never be deleted.
- A `retain_until` column on each table: it changes every adopter's invoice,
  entry and ledger tables and their typed clients, and an app's own table would
  need the column too. A side table keyed by table and row key does not.
- Triggers that stamp on issue: exact, but a trigger on every invoice, entry and
  ledger write for a value the two destructive paths recompute anyway.
- A separate Postgres schema for the archive: it needs its own grants and API
  exposure; the lifecycle schema already has both.

## Consequences

A row issued after the last stamp has no `retain_until` until the next run, so an
authorization layer sees a gap; the stamp job closes it. The fiscal year month
and the 7 and 10 year periods are the same for every organization. Apps' own
tables cannot declare `lifecycle.fiscal` yet. Revisit the triggers if a gap
shows up in practice.
