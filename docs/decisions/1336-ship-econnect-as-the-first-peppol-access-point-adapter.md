# 1336: Ship eConnect as the first Peppol access point adapter

- Status: accepted
- Date: 2026-12-09
- Summary: Ship eConnect as the first Peppol access point adapter, in `better-supabase/e-invoicing/econnect`, behind the versioned `EInvoiceChannel`

## Context

`better-supabase/e-invoicing` writes and reads Peppol BIS Billing 3.0 UBL, and
the invoices block has the `EInvoiceChannel` port and the delivery log, but
nothing delivered a document. Belgium enforces structured B2B e-invoicing over
Peppol from 1 January 2026, and the Netherlands plans it for 1 July 2030. An
app needs an access point (a certified Peppol service provider): it sends the
document over AS4, publishes the receiver in an SMP, and reports what happened.

The adapter is tested in CI without credentials, so the provider needs a public
API reference precise enough to fake, a sandbox a maintainer can open without a
sales contract, and webhooks the app can verify. Odoo, the reference product,
is an access point and SMP itself; better-supabase is a library and stays a
client of one.

We compared the providers with public API documentation:

- **eConnect** (Netherlands): a public developer site with the PSB API, an
  acceptance environment on the Peppol test network that a sandbox wizard
  opens, OAuth2 client credentials, an SMP registration API
  (`/api/v1/peppol/config/party/{partyId}`), a validator that runs the NPa's
  current artefacts (`/api/v1/generic/validate`), and hooks signed with
  HMAC-SHA256 over the raw body (`X-EConnect-Signature: sha256=…`) with a
  `sentOn` timestamp for replay protection. It supports NLCIUS and Invoice
  Responses, which the Dutch market needs.
- **Storecove**: a public API and a sandbox on request, but we found no
  documented signature on its webhooks.
- **Peppol.sh**, **Qvalia**, **Dativery**: public sandboxes or signed
  webhooks, but a smaller documented surface (no SMP registration API, or no
  validator) at the time of writing.

## Decision

Ship one adapter, `econnectChannel` in a new subpath
`better-supabase/e-invoicing/econnect`, behind the versioned `EInvoiceChannel`
(`apiVersion: 1`). It implements every method of the port:

- `send`: `POST /api/v1/{partyId}/salesInvoice/send` with an
  `X-EConnect-DocumentId` idempotency id; the PSB's document id is the message
  id.
- `lookup`: `GET /api/v1/peppol/deliveryOption`, which answers only for
  participants on Peppol (not the e-mail fallback).
- `status`, `receive` (list and download, or the ids a webhook names),
  `validate`, `register` and `registration`.
- `webhook`: verifies the signature with one or several secrets and the
  `sentOn` tolerance, and maps the topics (`InvoiceSent`, `InvoiceSentRetry`,
  `InvoiceSentError`, `InvoiceResponseReceived`, `MessageLevelStatusReceived`,
  `InvoiceReceived`) to `EInvoiceWebhookEvent`s.

The port gains optional `validate`, `register`, `registration` and `webhook`
methods and a `messageIds` context for `receive`. An optional method breaks
no existing channel, so `apiVersion` stays 1. The generic
`eInvoiceWebhook` handler in `better-supabase/e-invoicing` drives the block
from any channel's verified events. The adapter is plain `fetch` and Web
Crypto, so it runs on every WinterTC runtime and adds no dependency.

The tests fake the PSB with `tests/cli/fixtures/fake-fetch.ts` from the
shapes in eConnect's public documentation. Where the documentation names a
route but not its response fields (the status answer, the purchase invoice
list), the adapter reads the documented field names first and tolerates the
other likely shapes.

## Alternatives considered

- **Two adapters now (eConnect and Storecove)**: doubles the faked surface
  without a second set of credentials to check it, and Storecove's unsigned
  webhooks would need a different trust model (a shared token in the URL).
- **No adapter, only the port**: the state before this ADR; every app wrote the
  same OAuth, signature and topic mapping code.
- **Being an access point**: needs OpenPeppol certification, AS4 and an SMP
  operation; out of scope for a library.

## Consequences

- An app on Supabase can send, receive, register and follow deliveries over
  Peppol with configuration only.
- The response shapes the documentation leaves open are a guess until a
  maintainer runs the live suite: `testEInvoiceChannel(econnectChannel({…}),
  …)` against the acceptance environment with sandbox credentials, then a send
  to the sandbox party, a hook registered for the app's URL, and an inbound
  test document. Record what differs in the adapter and its fake.
- A second adapter joins as another subpath behind the same port; revisit the
  choice when a provider documents signed webhooks and an SMP API as fully.
