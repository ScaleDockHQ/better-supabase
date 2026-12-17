# 1456: Ship owner-statements as a standalone commerce block

- Status: accepted
- Date: 2026-12-17
- Summary: Add the `owner-statements` block (`better-supabase/blocks/owner-statements`) for periodic asset owner payouts across leases and rentals.

## Context

Fleet and property operators manage assets owned by third parties and settle
rent minus management fees and owner costs on a monthly, quarterly or annual
schedule.

## Decision

Add the `owner-statements` block (`src/sql/modules/owner-statements.ts` and
`src/blocks/owner-statements/`) with `owner_agreements`, `owner_statements` and
`owner_statement_lines`, idempotent `run_owner_statements`, approval and
idempotent payout functions, and `owner_statement.*` events.

## Alternatives considered

Folding owner payouts into `rentals` or `leases` was rejected because an owner
often holds assets spanning both blocks.

## Consequences

Applications install `owner-statements` alongside `leases`, `rentals` or both
and get one consolidated payout statement per owner and period.
