# 1367: Document links carry the open quantity of every line

- Status: accepted
- Date: 2026-12-11
- Summary: Document links carry the open quantity of every line, copy through app build functions and close apart from cancel

## Context

A quote becomes an order, an order becomes two partial deliveries and an
invoice, and a customer cancels one of them. Without a record of which line
was copied into which, the app cannot tell what is still open, cannot refuse
a second invoice for the same goods, and cannot decide whether an order may
be cancelled. Odoo and ERPNext keep a quantity per line on the source and a
reference on the copy. The repo has `orders`, `invoices` and `quotes`, but
no link between them, and closing a document without cancelling it has no
meaning today.

## Decision

- The `document-links` block adds `document_links`, an append-only table of
  `(source_type, source_id, source_line_id)` to
  `(target_type, target_id, target_line_id)` with a `quantity` and an
  optional `amount`, and `document_closures`, one row per closed document.
- `blocks.document-links.on` lists the types. A type has `lines` (table,
  parent column and quantity column), an optional `tolerance` fraction, a
  `cancel` status that means cancelled, and a `build` function. The presets
  `order`, `invoice` and `quote` read the installed blocks.
- A before-insert trigger locks the source line, sums the live links and
  refuses a link past the quantity and tolerance with
  `DOCUMENT_LINKS_OVER_QUANTITY`. `get_document_lines` returns each line's
  quantity, linked, open and `open`, `partly` or `done` status.
- A link is never deleted. When a target is cancelled, a trigger on its
  status column releases its links, which hands the quantity back. A trigger
  on the source refuses a cancel while a live link exists
  (`DOCUMENT_LINKS_LIVE`).
- `copy_document` is security invoker. It checks `document_links.link`,
  calls the target type's `build` function as the caller, then links the
  lines it returns, in one transaction. The block ships no builders: the
  target's draft shape belongs to the app. `link_documents` records links
  for documents that already exist.
- `close_document` and `reopen_document` change no status and post nothing.
  A closed document refuses new copies. With the `approvals` block
  installed, a document with a pending request can't be copied, closed or
  cancelled.

## Alternatives considered

- Closed and open-quantity columns on `orders`, `quotes` and
  `purchase_orders`. It changes other blocks and still has no home for a
  delivery or an app's own document.
- Default builders for quote to order and order to invoice. The tables'
  required columns differ per app, and a wrong default creates bad drafts.
- Deleting a link when its target is cancelled. It loses the history that
  the audit and the line status need.

## Consequences

Partial deliveries and invoices are safe against double copying, and a
cancel is refused or releases quantity as a rule rather than a convention.
Each copy-to path needs one build function in the app. The check runs per
source line under a row lock, so two clerks copying the same line serialize.
