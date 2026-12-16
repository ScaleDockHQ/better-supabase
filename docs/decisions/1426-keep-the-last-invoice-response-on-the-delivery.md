# 1426: Keep the last invoice response on the delivery

- Status: accepted
- Date: 2026-12-15
- Summary: `e_invoice_deliveries.response_code` holds the last Peppol response; no separate table

## Context

The library could read a Peppol Invoice Response, and the delivery log moved to
`approved` or `rejected`. It could not write or send one, and a buyer who said
"in process", "under query" or "paid" left no trace.

## Decision

`toInvoiceResponse` writes the BIS Invoice Response 3 document. A channel gets
an optional `respond`, which eConnect implements, and `respondToEInvoice` sends
an answer for a received document. `record_e_invoice_response` stores the code
in a nullable `response_code` column for both directions, moves the state when
the code ends it, and records `invoice.e_invoice_responded`. Codes have a rank,
so a late webhook changes nothing, and no clock is compared.

An answer can't be taken back, so `reserve_e_invoice_response` checks the caller
and stores the code with a UUID before the channel sends it. The UUID is the
access point's idempotency id, and a retry after a failed send gets the same one.
Another code is refused until the first is recorded, or until the caller says that
it did not arrive. A reservation that nobody finishes runs out after five
minutes. `accept_e_invoice` issues the bill and approves its document in one
transaction, and every way to approve or reject a received document needs a
person.

A response comes from the network, so `applyInvoiceResponse` compares its sender
and document with the invoice that was sent.

## Alternatives considered

- A table with every response. The event already keeps the history in the
  outbox, and no list or rule reads more than the last code.
- More delivery states, such as `under_query` and `paid`. Every consumer of the
  state machine would have to handle them, and `paid` is the invoice's own state.
- Answer inside `acceptEInvoice`. A failed call to the access point would then
  leave an issued bill with an error. Two calls have two clear outcomes.

## Consequences

An app upgrades its SQL for the new column and function before it applies
responses. `applyInvoiceResponse` now changes a delivery for `IP` and `UQ`, and
a message level response no longer approves one.
