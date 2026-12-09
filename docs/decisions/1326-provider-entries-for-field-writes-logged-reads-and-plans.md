# 1326: Add provider entries for field writes, logged reads and plans

- Status: accepted
- Date: 2026-12-09

## Context

An authorization library can enforce more than a permission key per table. It can guard writes per column in the database, mask reads through a view, answer a read only through a function that checks a purpose and writes an audit row, and limit a grant to the tenants on a plan. better-supabase blocks guard columns themselves, `subjects` logs reads itself (`subject.accessed`), and entities hide methods behind a flag (ADR 0922), so without a way to say what the provider already does, a block repeats the check, logs a read twice or reads through a plain select that the provider removed. Invariant 15 forbids depending on such a library; the contract is the only way in.

## Decision

`AuthorizationProvider` (`src/config/authorization.ts`) gets four optional entries and stays at `apiVersion: 1`, as every earlier optional member did:

- `fieldWrites`, by table: the columns the provider guards, and the hint of its `42501`. `ctx.fieldWrites(table)` answers it in SQL modules.
- `fieldViews`, by table: the masked view and an optional `fieldsColumn`. Rows carry its value as `fields` (`RowFields`: column to `{ read, write }`).
- `readLogged`, by table: the logged read function, its permission key and its argument names. The caller's purpose is the new `RequestContext.purpose`.
- `functions.tenantsWithPlan`: a set template over `{plan}` and `{scope}`.

The `providerReads()` plugin (`src/core/provider-reads.ts`) applies `fieldViews` and `readLogged` to reads. A logged read becomes `SelectOp.source`, which the executors already send with `rpc()` as a POST, and it must name primary keys. A `subjects` record type on a `readLogged` table has `auditReads` turned off in the module context, so the read is logged once. `@bsb access` tags take `plan=`, and entities declare `plan`, which `entityPlanHooks()` (`src/blocks/entity-plans.ts`) enforces like `flag`, through the existing `createBlocks({ hooks })`. `testAuthorizationProvider` checks the entries.

## Alternatives considered

- **Bump `apiVersion` to 2.** Optional members break no provider; a bump would force every adapter to change for nothing.
- **Route logged reads in the repository core.** A plugin keeps the core free of provider knowledge and reuses `SelectOp.source`; a core change would run for every read.
- **Let a logged read run without ids.** The function writes one audit row per returned row, and filters and limits apply after it, so an open query would log rows the caller never saw. Refusing it fails closed.
- **A `plans` option on `createBlocks`.** It added about 100 bytes to the first-load JavaScript of every route of the Next.js example, which the baselines refuse and an update never raises. The hooks are a separate export that apps opt into, and the app answers the check with the same set the policies use.

## Consequences

A provider without the entries changes nothing, and no rendered SQL changes. A provider that supplies them removes duplicate guards and duplicate read logs. No existing block has a permission-driven column guard to skip yet, so `ctx.fieldWrites` is the hook for new ones. Revisit the id requirement if a provider's function can limit by filter itself.
