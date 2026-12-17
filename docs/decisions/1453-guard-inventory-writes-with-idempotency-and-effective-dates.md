# 1453: Guard inventory writes with advisory-locked idempotency keys and effective dates

- Status: accepted
- Date: 2026-12-17
- Summary: Add `stock_requests` idempotency table, period checks via `options.timeZone`, and `effective_at` on inventory writes.

## Context

Network retries on stock receipts, adjustments and supplier returns can double
book inventory movements. Backdated movements also need to respect closed
accounting periods in the tenant's time zone.

## Decision

Add `stock_requests` in `src/sql/modules/inventory-extensions.ts` with
advisory-locked key checks (raising `STOCK_REQUEST_REUSED` on argument
mismatch), validate `effective_at` against `periods` using `options.timeZone`
(raising `STOCK_PERIOD_CLOSED`), and add `options.oneAllocationPerLine`.

## Alternatives considered

Relying only on client-side deduplication was rejected because retries from
workers and webhooks happen across processes.

## Consequences

Every inventory write can safely retry with an `idempotency_key` and book into
an explicit effective date without crossing a closed period.
