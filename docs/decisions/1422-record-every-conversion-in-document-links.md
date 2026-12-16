# 1422: Record every conversion in document-links

- Status: accepted
- Date: 2026-12-16
- Summary: document-links is the one store of where a document came from; old lineage is copied into it

## Context

Where a document came from was kept in four ways. `quotes`, `orders`, `invoices`,
`purchase_orders` and `employees` had `origin_type` and `origin_id`. Some rows had a
foreign key such as `orders.quote_id`. Some conversions wrote a `created_from`
relation. `invoice_from_sources` kept quantities in `invoice_line_sources`. No
conversion wrote to `document-links`, the block that keeps quantities per line, refuses
too much and hands a quantity back.

So a payment could not be followed back to its deal, an order could be cancelled
while its invoice was live, and five steps had no conversion at all: quote to
contract, contract to invoice, purchase order to bill, work order to time and
invoice, and order to invoice. Subject types were also written as literals, so a
renamed entity broke the link.

## Decision

`document-links` is the store. Each conversion calls one helper, `flowLink` in
`src/sql/links.ts`, which writes through `record_document_flow` in the conversion's own
transaction. A link has a `kind`. `copy` takes lines or the whole document: it
counts against the source, and the source can't be cancelled while it is live.
`lineage` records the origin only.

Each block describes its documents in `contributes["document-links"]`: the type, the
table, its read permission, its lines, its cancelled statuses and the lineage it
stored before. The type comes from the naming map. `blocks.document-links.on` adds an
app's own tables and overrides a setting.

The open quantity is per target type. An order line is shipped once and invoiced
once, and the two don't take from each other.

The missing conversions are `contract_from_quote`, `invoice_from_order`,
`invoice_from_contract`, `invoice_from_purchase_order`, `time_from_work_order` and
`invoice_from_work_order`. They write drafts, so they stay open to agents (ADR 1395).
`invoices.from_order` and `contracts.from_quote` are automation actions.

Installing the block, or upgrading it from version 1, copies the old lineage: line
quantities first, then origin columns and foreign keys, then `created_from`
relations. The quantity check is off for the copy, because what was billed was
billed. A second run adds nothing. Where the old row had no quantity the link is
`lineage`, not a guess at the lines. An origin type that is no record type name
stays in its column only.

### What stays for one release

`origin_type`, `origin_id`, the foreign keys, `invoice_line_sources` and the
`created_from` relations are kept and still written. An app reads those columns
in its own SQL and through `gen`, and `relations.lineage` reads the relations, so
dropping them now would break code with no step in between. A later major drops the
`created_from` rows that conversions write. The columns that carry a constraint, such
as `orders.quote_id`, are the block's own data and not only lineage.

## Alternatives considered

- **`created_from` relations as the store.** They have no quantity, no release and no
  cancel guard, and `relations` is a block many apps leave out.
- **A new lineage table.** `document-links` already had the table, the events and the
  guards.
- **Copy old headers as `copy` links.** Every old quote would be locked against
  changes by an order that may have taken half of it.

## Consequences

With the block installed, an order with a live invoice can't be cancelled, and
neither can a quote with a live order be withdrawn. `on: { quote: { cancel: false } }`
turns that off per type. Without the block, conversions keep their columns and the
five new functions that need it are not installed, except `invoice_from_order`.

A saga that undoes a flow can release a step's links, and a composite can call
`record_document_flow` in its own transaction.
