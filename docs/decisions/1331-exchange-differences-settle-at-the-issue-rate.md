# 1331: Settle foreign currency documents at their issue rate and revalue at period end

- Status: accepted
- Date: 2026-12-09
- Summary: Foreign currency documents settle at their issue rate; period-end revaluation reverses on the next period's first day

## Context

`accounting` stored manual exchange rates and booked each foreign currency
document at the rate on its date. A payment at another rate booked the bank and
the receivable at the payment date's rate, so the receivable never cleared in the
functional currency and the exchange difference stayed inside the receivable.
There was no feed, no realized difference and no revaluation. Odoo posts a
realized difference when a payment settles at another rate and offers an
unrealized currencies adjustment with a reversal date.

## Decision

- The rate snapshot of a document is the `fx_rate` its entry line already stores
  when the document posts. No new column: the books, not the document, are the
  record of the rate it was booked at.
- A line may carry `settles: { sourceType, sourceId }`. `accounting_post_source`
  then takes the functional amount from the snapshot of the settled document's
  entry (same account and currency), keeps the other lines at the entry date's
  rate and posts the difference to the `fx_gain` (credit) or `fx_loss` (debit)
  role in the same entry. Invoice payments set it; a document without a posted
  entry books as before.
- `revalue_accounting_currencies(tenant, as_of, reverse_on)` adjusts the open
  foreign balances of receivable, payable, bank and reconcilable accounts to the
  closing rate in one general journal entry, balanced against `fx_gain` and
  `fx_loss`, and reverses it on `reverse_on` (default the first day after the
  period that holds `as_of`). The adjustment lines keep their currency with a
  zero amount in it, so the balance in the currency never changes. One entry per
  date: a second run returns the first.
- `FxRateProvider` is a versioned port (`apiVersion: 1`). `ecbRateProvider`
  parses the ECB reference rates XML with no dependency and keeps rates as
  decimal text; cross rates divide `bigint`s scaled to 12 places. The fetch runs
  from the `accounting.fx-rates` block timer (`blockSchedules`), stores rates
  with `set_accounting_fx_rates` and never replaces a rate that is already stored
  for its pair and date, so a manual rate wins.

## Alternatives considered

- A snapshot column on `invoices`: touches the invoices module, its import and
  every app's table for a value the entry already holds.
- One unrealized account apart from `fx_gain` and `fx_loss`: Odoo has one; the
  generic chart maps two roles and the reversal nets the unrealized part out, so
  a second pair adds mapping work for no extra information.
- Storing only the currencies in use: a new currency's first document would fail
  with `ACCOUNTING_FX_RATE_MISSING` until the next fetch; 29 rows a day is cheaper.

## Consequences

A payment on a foreign invoice now posts a third line when the rate moved, and
needs an account on the `fx_gain` or `fx_loss` role (`ACCOUNTING_FX_ACCOUNT_MISSING`;
the generic chart maps both). A payment reversal books at its own date's rate
rather than mirroring the payment line by line. Party payments and credit
applications settle at their own rate for now. Consolidation and intercompany
stay open.
