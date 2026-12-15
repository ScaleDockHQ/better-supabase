# 1324: Variant-wide reorder events are best effort

- Status: accepted
- Date: 2026-12-08
- Summary: The variant-wide `stock.reorder_point_reached` event is best effort under concurrent changes at two locations; the low-variant reads are exact

## Context

The inventory option `reorder: "variant"` keeps one reorder setting per variant
across its locations, and `stock.reorder_point_reached` without a `locationId`
fires when a change at one level takes the variant's available stock, summed
over the locations, to that point. `move_stock` and `reserve_stock` lock only
the level row they change. Two transactions that change the same variant at two
locations at once each sum the levels without the other's uncommitted change,
so the crossing can be seen by both (two events) or by neither (none).

Making it exact means serializing every change of a variant across its
locations: a per-variant lock taken before the level lock in each function that
changes available stock. Taking it after the level lock, around the sum, lets a
transfer (two levels in one transaction) deadlock with a single adjustment at
its second location. Taking it first is deadlock free for one variant, but
transactions that move several variants at different locations in a different
order (two transfers) then deadlock where they don't today, and every movement
of a busy variant waits on every other location's.

## Decision

The variant-wide event is best effort, at most one per crossing in the
transaction that sees it and possibly zero or two under concurrent changes at
different locations. The reads (`overview().lowVariants`, `lowVariantCount` and
the variant page's `status`) sum the levels when they run and are exact. The
docs of the inventory block say so, and point a job that must not miss a low
variant at `lowVariants`. The per-level event keeps its row lock and stays
exact.

## Alternatives considered

- A per-variant advisory lock around the sum: deadlocks a transfer with a
  concurrent single movement at its target.
- A per-variant lock at the start of every stock function: exact, but adds
  contention for every movement of the variant and deadlocks between
  multi-variant transactions in different orders.
- A "below the point" flag on the settings row, flipped by an update: the
  update takes the same row lock, with the same deadlocks.

## Consequences

Apps that act on the event (a purchase suggestion, a notification) handle a
duplicate and treat a missing event as possible; a scheduled read of
`lowVariants` catches what the event missed. Revisit if the stock functions
take one lock order for all the variants of a transaction.
