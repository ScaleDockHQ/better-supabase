# 1411: Purchase order functions an app can wrap

- Status: accepted
- Date: 2026-12-15
- Summary: `purchaseOrderFunctions: "unchecked"` renders the purchase order writes under `_unchecked` names for the service role only, and the options that fit them to an app's own tables

## Context

`purchaseOrderFunctions` was on or off. An app that owns its purchase order
tables and checks access in its own function could only turn it off and copy the
stock rules: incoming quantities, weighted average cost, lots and receipts. The
functions also fixed choices that an app's tables make differently: a supplier
with a type, a required location, one location per receipt, one receipt line
per order line and a cost in the variant's own currency.

## Decision

`"unchecked"` renders the save, place, receive, cancel and close functions
under `_unchecked` names, without the permission check, executable by the
service role only. The app calls them from its own `security definer` function.
Whatever writes an order for a user is left out, as with `false`.

`purchaseSupplier`, `optionalPurchaseLocation` and `overReceipt: "confirm"` are
opt-in, as are the `receivedAt`, `closedAt` and `cancelledAt` columns and the
permission key of each step. For every app, a receipt line takes its own
location, an order line can come in on several receipt lines, a unit cost is
converted at the order's exchange rate, a draft can have no lines, and closing
moves what is still owed to the canceled quantity.

## Alternatives considered

- Drop the check under the same names. The drop ship and RFQ award functions
  rely on `upsert_purchase_order` to check the caller, so they would have
  opened with it.
- A hook before the check, or a parameter that skips it. A caller can pass a
  parameter, and a hook can't grant what the check refuses.
- Split the functions into a checked shell and an unchecked body for everyone.
  It adds six functions to every install for a case most apps don't have.

## Consequences

`upsert_purchase_order` gets an `exchange_rate` argument, so the old signature
is dropped and grants on it have to be declared again. A wrapper that forgets
its own check is open to whoever can execute it, and the docs page says so.
Revisit the list of left-out functions when an app needs requisitions or drop
ship behind its own check.
