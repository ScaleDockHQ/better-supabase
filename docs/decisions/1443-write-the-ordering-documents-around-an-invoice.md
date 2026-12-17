# 1443: Write the ordering documents around an invoice

- Status: accepted
- Date: 2026-12-16
- Summary: `toUblOrder`, `toUblOrderResponse`, `toUblDespatchAdvice` and `toUblCatalogue` in `e-invoicing`, sent through an optional `sendDocument`

## Context

The inventory, RFQ, shipment and catalog blocks hold everything a supplier or a
customer needs to automate a purchase, and the library could write invoices only.
Peppol has a specification for each of these documents next to the invoice one,
and a company that takes Peppol invoices often takes Peppol orders too.

## Decision

`better-supabase/e-invoicing` writes four documents and reads the order, after
the OpenPeppol post-award release in `SPEC_PINS.peppolPostAward`. The documents
stay on UBL 2.1, which Peppol binds. The writers are pure functions over the
blocks' public types. A block knows a line by its variant, so the app gives the
item's name and numbers in an `item` callback.

`EInvoiceChannel` gets an optional `sendDocument`, in API version 1. `send` keeps
its signature, because its context requires the invoice behind the document and an
order has none. The writers throw for what the Peppol rules refuse and the types
can't say. `parseXml` in `core/xml.ts` is now the one way the e-invoicing readers
parse a document: it refuses a document type declaration and a document over 32
million characters.

## Alternatives considered

- Let `send` take the new `type` values. An access point written against the
  contract would get an order it sends as an invoice, and TypeScript would accept
  it.
- Read the item from the catalog block. The writers would need a client, and an
  app with its own products could not use them.
- Write UBL 2.5. No Peppol receiver takes it.
- A delivery log for these documents, as invoices have. Nobody has asked for it,
  and it would put SQL in three blocks.

## Consequences

An order response or a despatch advice that comes back is not read yet, and the
eConnect webhooks for orders stay ignored. The Peppol files have no licence that
lets us keep them in the repository, so the output was checked against them by
hand: repeat that when the pin moves.
