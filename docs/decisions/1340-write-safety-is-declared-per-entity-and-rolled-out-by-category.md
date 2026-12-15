# 1340: Write safety is declared per entity and rolled out by category

- Status: accepted
- Date: 2026-12-10
- Summary: Write safety stays declared per entity and is rolled out by category; the gap lists and the entity matrix enforce it

## Context

ADR 0809 gave the library the `STALE_WRITE` conflict, the `idempotencyKey` of a
create and the `expectedVersion` and `idempotent` fields of an entity surface.
It applied them to tasks, deals and quotes and left the rest on two gap lists in
`tests/blocks/write-safety-gaps.ts`. The roadmap asks whether every mutable
entity should take both by default, as Frappe does with `modified` and as HTTP
APIs do with `If-Match` and `Idempotency-Key`. Agents retry calls more often
than people do, so a duplicate create or a lost update is likelier than it was.

## Decision

Write safety stays declared per entity, not applied implicitly by
`defineBlock`, and the gap lists stay the enforcement.

- **Why not a default.** A guard changes a function's behavior: an update that
  carries `expectedVersion` compares it on the locked row, and an entity whose
  update is several statements, a state machine or an upsert needs a per-entity
  decision about which row the version belongs to. A blanket default would also
  change the SQL of every module, and with it every golden file and migration,
  in one release. The declaration lets each block opt in with its own tests.
- **What a block does.** An editable entity declares `expectedVersion: true`
  once its update function takes the key and compares it to `updated_at` on the
  locked row, raising `STALE_WRITE` (`BS409`). An entity with a create declares
  `idempotent: ["create"]` once its client wraps the create in `idempotentCall`.
  The comparison key travels inside the update's existing `attrs` or `changes`
  object, so no function signature changes and no overload has to be dropped.
- **What enforces it.** `write-safety.test.ts` fails on an editable entity that
  neither declares the guard nor sits on a gap list, and on a listed entity that
  already declares it. A new block therefore cannot ship an unguarded entity
  without an explicit, reviewed gap entry, and the lists only shrink.
- **What the matrix shows.** `docs/agents/entity-matrix.md` gets an `Expected
  version` and an `Idempotent` column, so the coverage reads from one table.
- **Rollout order.** By risk, in follow-up slices that each remove entries from
  the lists: money documents first (invoices, then bills, orders, expenses),
  then parties (contacts), then catalog and people records, then configuration.
  This ADR's slice does `invoices.invoice`: `update_invoice` compares
  `expectedVersion`, and `create` takes `idempotencyKey`.
- **HTTP.** The generated OpenAPI maps the header form to the same arguments:
  `If-Match` carries the `updatedAt` the caller read, and `Idempotency-Key`
  carries the key. That mapping is the next step and is not part of this slice.

## Alternatives considered

- Compare `updated_at` in every update through a shared trigger. A
  before-update trigger cannot see what the caller read, so it would need a
  session variable per call, and it would refuse writes the caller never meant
  to guard.
- An integer `version` column on every table. ADR 0809 already rejected it:
  `updated_at` exists on every table and needs no migration of existing rows.
- Make the guard mandatory with `expectedVersion` required in the input. It
  would break every existing caller, and a read-modify-write that holds no
  stale copy has nothing to compare.

## Consequences

Coverage grows one reviewed slice at a time and shows in the matrix. A caller
that wants safety passes the version it read; a caller that omits it keeps the
old last-writer-wins behavior, so the change is not breaking. The cost is that
full coverage takes several slices. Revisit this when the gap lists are short
enough that a default for the remainder is cheaper than the declarations.
