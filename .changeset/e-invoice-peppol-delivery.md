---
"better-supabase": minor
---

Peppol delivery and validation for e-invoices.

- New subpath `better-supabase/e-invoicing/econnect`: `econnectChannel`, an `EInvoiceChannel` for the eConnect access point (acceptance sandbox by default) that sends, looks buyers up, reports status, receives, validates, registers parties at its SMP and verifies its HMAC-signed webhooks.
- `better-supabase/e-invoicing` adds the `EInvoiceValidator` port with `coreRulesValidator()` (offline: a listed subset of the EN 16931, Peppol BIS Billing 3.0 and Dutch NLCIUS rules with their official ids), `channelValidator(channel)` and `allValidators`, the `eInvoiceWebhook` request handler, and `E_INVOICE_ARTEFACTS`. `SPEC_PINS` pins `peppolBisArtefacts` (3.0.22-hotfix) and `nlciusArtefacts` (2026-05), and doctor rule BS740 warns once the next artefact set is due.
- `EInvoiceChannel` gains the optional `validate`, `register`, `registration` and `webhook` methods; `status` may report `queued` and `approved`; `send` may return the `state` it reached; `receive` gets `messageIds`. `apiVersion` stays 1.
- The invoices block's delivery log has the states `ready`, `queued`, `pending`, `delivered`, `approved`, `rejected`, `received` and `unmatched`, with the moves in `E_INVOICE_DELIVERY_TRANSITIONS`. `sendEInvoice` takes a `validator`, logs a document as `ready` before it sends and `queued` after (previously `pending`), and reuses the `ready` row after a failed send. New methods: `applyEInvoiceStatus`, `findEInvoiceDelivery`, `findEInvoiceParty`, `registerEInvoiceParticipant`, `syncEInvoiceRegistrations`, `setEInvoiceRegistration` and `eInvoiceRegistrations`. `syncEInvoices` also checks queued deliveries and returns `moved`. Each delivery row has `retentionRequired`, set once a document has a message id, for the data-lifecycle fiscal retention hold. New event `invoice.e_invoice_approved`.
- Run `better-supabase upgrade`: `e_invoice_deliveries` gets `retention_required` and a nullable `message_id`, `e_invoice_endpoints` gets the registration columns, and `set_e_invoice_delivery_state` takes a `message_id`.
- `better-supabase/testing` adds `testEInvoiceValidator`; `testEInvoiceChannel` checks the new optional methods and takes `registered`.
