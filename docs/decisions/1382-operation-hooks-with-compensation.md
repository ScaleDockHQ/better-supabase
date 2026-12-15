# 1382: Operation hooks with compensation on multi-step block operations

- Status: accepted
- Date: 2026-12-11
- Summary: Multi-step block operations expose named, typed hooks with compensation; a hook can only refuse, which rolls the operation back

## Context

`withBlockHooks` (ADR 0015) wraps one block method with `before` and `after`
functions. A business operation such as `orders.checkout` is several steps:
price the cart, place the order and reserve stock, create the payment, store
it. Apps that need a rule between two of those steps (hold stock in a
warehouse system once the order exists) forked the block or used database
triggers, and both break on a block upgrade. A method hook can't help: it sees
only the call and the final result, and an `after` hook can't change a result
(invariant 5). Medusa's workflow hooks with compensation functions solve this,
and the Workflow SDK world in this repository already runs durable steps.

## Decision

A block with a multi-step operation starts an operation with `startOperation`
(`src/core/block-operations.ts`), registers an undo with `compensate` after
each committed step, and calls `hook(name, data)` at named points. The app
passes `operationHooks`, keyed by hook name: a function, or `{ run, compensate
}`, typed by the block's `...OperationHooks` map. `defineOperationHooks` fills
in `apiVersion: 1` (invariant 10), and an unknown API version throws when the
operation starts.

A handler gets a copy of its step's data and the call's `additionalData`,
checked by the block's `additionalData` Standard Schema, so it can't change
what the block committed. Its only effect is to refuse: a returned `DbError` or
a throw rolls the operation back. Every registered compensation runs in
reverse order, the block's own steps included, a compensation that throws is
logged and does not stop the rest, and the caller gets the handler's error. A
failed handler's own `compensate` does not run. This is the one documented
exception to "a hook never changes a result": it turns a committed result
into an error after undoing it.

`orders.checkout` is the first adopter, with `cartPriced`, `orderPlaced` and
`paymentCreated`; its own compensation cancels the order it placed. Durability
is the app's choice: running each step as a Workflow SDK step makes the
compensations survive a restart. `testOperationHooks` in `better-supabase/testing`
is the conformance kit.

## Alternatives considered

- Running every operation as a Workflow SDK workflow. That makes the `workflow`
  package a requirement of every block and moves a request into a queue.
- Extending `before` and `after` of `withBlockHooks` with a compensation. They
  wrap a whole method, so they can't sit between steps.
- Database triggers only. They run in the transaction but can't reach payment
  providers or other services.

## Consequences

Apps customize checkout and keep block upgrades. Other blocks adopt the same
helper one operation at a time. A compensation is best effort when the process
dies mid-rollback; apps that need more run the steps in a workflow.
