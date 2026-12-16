# 1424: Test a business flow in one transaction

- Status: accepted
- Date: 2026-12-16

## Context

The steps of a flow were each tested in their own block, with the event of the step
before written by hand. Nobody ran deal, quote, order, invoice and payment as a chain
with the automations that join them. Doing so found three defects: the service role
could not link records whose type has a read permission, so `orders.from_quote` failed
after it had made the order; the default automation "Draft a quote for each won deal"
was declared and never installed; and no trace led back to the deal.

## Decision

`testFlow(options, fn)` in `better-supabase/testing` runs a flow through the real SQL,
in one transaction that always rolls back. `as(user)` gives the app's own block clients
under that user's claims. Before each statement it sets the role, the claims and the
cause, and it opens a savepoint, so a refused call is a result to assert on.

`drain()` hands the new events to the organization's own automations, runs their
actions as the service role with the event as their cause, and repeats until no event
is left. It fails on a failed action and after 25 rounds. It reads `outbox.history`
and not the relay, because the relay only takes events of committed transactions.

`expectTrace` and `expectEvents` check the result. The app passes its own clients and
actions, so the helper knows no block except automations, outbox and document-links.

## Alternatives considered

- **Commit and clean up.** It tests the relay too, but leaves rows behind after a crash
  and can't run beside other tests of one organization.
- **A flow definition as the first argument.** There is no definition of a process to
  pass yet. When there is one, it can supply `actions` and the expected trace.

## Consequences

`now()` is the same for the whole flow, so a flow can't test a deadline that passes.
Deferred constraints run at the end. The relay, its retries and its dead letters keep
their own tests. `tests/integration/order-to-cash.integration.test.ts` is the first
flow.
