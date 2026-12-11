---
"better-supabase": minor
---

Invoices now take write safety. `invoices.update` takes `expectedVersion`, the invoice's new `updatedAt` as you read it, and refuses a stale update with the `STALE_WRITE` conflict, compared on the locked row inside `update_invoice`. `invoices.create` takes an `idempotencyKey` when `createInvoices` gets the `idempotency` option, so a retry returns the first draft. An app that passes neither keeps the old behavior. ADR 1340 decides how the rest of the entities follow.
