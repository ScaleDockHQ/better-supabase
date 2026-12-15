# 1322: Allocation releases keep what was fulfilled, and app SQL gets unchecked entry points

- Status: accepted
- Date: 2026-12-08
- Summary: A release keeps what a part-fulfilled allocation delivered, a transfer leaves it on the old document, and options add unchecked entry points, row deletion, held-only and merged transfers
- Amends: [0640](0640-inventory-reads-partial-allocation-moves-and-contact-reads.md)

## Context

ADR 0640 added partial `release_allocation` and `transfer_allocation`. Apps
that hold stock from flows of their own (a task, an invoice) kept hand-written
copies of both, for four reported differences. Checked against the module
source:

1. Both functions check the reserve permission for every caller but the service
   role. An app's own `security definer` function runs with its caller's claims,
   so it can't call them for a caller who holds the app's key but not the
   block's. The orders and quotes blocks work around this by swapping the JWT
   claims to the service role around the call.
2. A partial release frees backorder before held stock. Freeing held stock first
   hands it to `fill_backorders`, oldest allocation first, which can be the
   same allocation; the release lowers what the document needs, so the stock it
   holds should keep serving the rest. Only backorder-first is defensible, so it
   stays and gets no option.
3. A full release of a partly fulfilled allocation set it to `released` with its
   old quantity. `restore_allocation` refuses a released allocation, so a
   cancelled shipment of that document could no longer come back, and the
   status hid what was delivered. This is a bug.
4. A whole transfer renamed the row, fulfilled quantity included, so the new
   document showed deliveries it never made. This is a bug too. Moving the
   backorder along and creating a second allocation on a target line that
   already has one are both valid, but some apps want the other choice.

## Decision

A release that closes a partly fulfilled allocation sets its quantity to what
was fulfilled and its status to `fulfilled`, in `release_allocation` and
`release_allocations`. A transfer moves only what is left to fulfill: a partly
fulfilled allocation splits, and the old document keeps the fulfilled part as
`fulfilled`. These change the SQL of every install.

Four inventory options, all off by default, cover the rest
(`src/sql/modules/inventory-release-transfer.ts`):

- `uncheckedAllocations` renders `release_allocation_unchecked` and
  `transfer_allocation_unchecked`: the same body without the permission check,
  `security definer`, executable by the service role only (the house pattern
  of `list_comments_unchecked`). They are security definer because they write
  the block's allocation and level rows, which no API role may write; they
  skip the check because their caller, the app's own security definer
  function, made it; and they are safe because no API role can execute them.
- `releasedAllocations: "delete"` deletes the row of a released allocation that
  fulfilled nothing.
- `transferBackorders: false` makes a transfer move held stock only.
- `mergeTransfers` adds a transfer to the target line's open allocation of the
  same variant and location, and deletes a whole source row it merged.

## Alternatives considered

- A permission key per document type, read through `ctx.namedKey`. It keeps the
  check inside the block, but the app's flows (tasks, invoices) have keys and
  rules the block can't know, such as a task assignee. The app checks better
  than a key per document type could.
- Swapping the claims to the service role, as the orders block does. It works
  but hides the bypass in a session setting; a named entry point is visible in
  grants and in review.
- An option for held-first release. It only reorders which allocation gets the
  freed stock, through `fill_backorders`, so it isn't a different policy.

## Consequences

Apps drop their copies of both functions. A partly fulfilled allocation's
quantity now changes on release, so a report that read `quantity` of released
rows for the original demand reads the event payload instead. The orders and
quotes blocks still swap claims; moving them to the unchecked entry points
would need the option on for them, and is left for later.
