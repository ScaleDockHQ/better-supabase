# 1434: Declare the status machines of a block

- Status: accepted
- Date: 2026-12-16

## Context

A block wrote the values of a status column in a check, the allowed moves in the
`if` statements of its functions, and the event of a move by hand. Counted on
`main` at 88d3abeac, 214 status columns in 110 modules had their own check, and
five of them recorded a `<record>.status_changed` event.

That left three gaps:

- A function that forgot a check allowed a move no other function did. Moving an
  application to the last stage of its pipeline closed it as hired, which let an
  agent around the human-only `close_application` (ADR 1395).
- The human-only check sat in the function, so a direct update by a role with a
  grant on the table, or a second function, had none.
- An automation could run on `invoice.issued` only because the block recorded
  it. Most moves had no event.

`order_payments` also spelled its last state `canceled`, while every other
document says `cancelled`.

## Decision

A module lists `machines` (`src/sql/machines.ts`): the entity, the table and
column, the states, the initial and final ones, and named transitions with an
optional permission, approval and human-only flag. The SQL of the module gets
four things from it:

- `statesCheck` writes the column's check.
- An `after update` trigger refuses a move the machine doesn't have, for every
  caller. A human-only move needs a person by every route, a direct update by a
  client role needs the move's permission, and a move with an approval waits for
  its pending request. An `after insert` trigger refuses a record that starts in
  a state only a person can reach.
- With the `state-machine` module each move gets a `status_history` row.
- The module records `<entity>.status_changed` with `from`, `to` and
  `transition`. A machine with `event: "block"` keeps the event its module
  already recorded, which gains `transition`.

The guard runs after the update because only then does the row hold what other
triggers wrote. It is `security invoker`, so `current_user` tells a client
role's own update from one a block function makes.

An import run sets any state. An app's own machine over the table replaces the
edges and the history, and the human-only moves stay. One of the two records the
event: the block when the machine has the name of its record, else the machine. A table the app owns has
no edge check, because its other statements may use moves we don't know.

An automation's trigger may name the transition,
`invoice.status_changed:write_off`. The rules on the bare event run for it too.

The modules of the order-to-cash, procure-to-pay and hire-to-pay flows declare
39 machines. `tests/sql/status-columns.test.ts` lists the 176 columns in 101
modules that still have their own check. It fails on a new one and on an entry
that is no longer needed, so the list only gets shorter.

`orders` version 7 renames the stored payment status `canceled` to `cancelled`.
`record_payment` still takes `canceled`, the word of the provider interface.
Every other stored value stays valid as it is: shifts, swaps, tasks and
checkout sessions keep `canceled`.

## Alternatives considered

- **Register every block's machine with the `state-machine` module.** Its
  trigger needs the module installed, so an app without it would lose the guard.
  The `subscriptions` machine stays there, because its block requires it.
- **Keep the checks in the functions and generate only the event.** It leaves
  the direct update and the second function unguarded.
- **Let the service role make any move.** A job that writes an impossible move
  is a bug we want to see. An import run and an app's own machine are the two
  ways out, and both are written down.
- **Move all modules at once.** Each machine needs someone to read every
  function that writes the column. The ratchet lets that happen one module at a
  time.

## Consequences

A status update by trusted SQL along an undeclared move now fails, also in an
app's own job. An upgrade step that rewrites a guarded status sets an import run
for that statement.

Leave requests, timesheets and expense reports have no status column: their
status comes from dates and approval rows. They are not machines of this kind.

A function can still make a move its machine lacks, as `send_quote` did with
`workingCopy`. `tests/sql/machine-writers.test.ts` finds the options that change
which states a writing function names, and runs those functions from every state.

`tests/sql/machines-db.test.ts` tries every pair of states of every machine in
Postgres, as the service role, a person, an agent and an OAuth client, through a
function and as a direct update. A new machine is covered as soon as it is
declared.
