# 1468: One client binds a role first and has every way to query on it

- Status: accepted
- Date: 2026-12-26
- Summary: `better-supabase/database` has no query surface until a role is bound; the bound `db` has the repositories, a typed SQL builder that plugins scope, streams and transactions over direct Postgres, and the repositories alone over PostgREST.

## Context

A caller picked between `connect(client)`, `server.db()`, `admin()`, `createPostgres().asUser(claims)`, `transactionFor(claims, fn)` and `queryRaw`. Each can do other things, and nothing marks which of them run without RLS. A join or a report over direct Postgres meant `queryRaw`, which has no types, no casing, no codecs, and no tenant filter from the plugins. PRODUCT.md also ruled out "an ORM that bypasses PostgREST and RLS", while direct Postgres under RLS has shipped since the Postgres executor.

## Decision

1. `createDatabase(definition, transport)` returns an object with `as(claims)`, `asAnon()` and `asService()` and nothing else. Reading a table or `$sql` on it is a type error and throws at run time. `as()` binds only `authenticated` and `anon`, copies the claims, and trusts them: verifying the token stays the caller's job. Service access has its own method.
2. The transport is an option. `{ postgres }` gives everything. `{ client }` takes a function from the role to a Supabase client; `$sql` and `$transaction` are then absent from the type and fail as `unsupported`.
3. `db.$sql` is a builder over the generated schema. It extends the compiler the repositories use, so filters, casing, codecs, quoting and the tenant guard on upserts have one implementation. The library makes up every alias, values are always parameters, and an update or delete needs `where()` or `allowAll()`.
4. The builder runs the plugins. Each table reference (joins, subqueries, `with` queries, set operations) goes through `transformQuery` as a read of its own, and its filter lands in that reference's `where`, or in the `on` clause of a left join. Writes also run `beforeMutation` and `afterMutation`. A rewrite the statement can't carry is refused. `raw()` can't be scoped, so with a plugin that filters rows it needs `{ unscoped: true }`.
5. Every query uses the transaction-local role and claims of `createPostgres()`. A stream holds one such transaction open around `declare ... cursor` and throws its errors. A statement sent after its transaction ended is refused, because the pooled connection has no role by then.
6. The new code lives in its own entry. `connect()`, `createServer()` and `postgres.transaction()` keep working.

## Alternatives considered

- **Kysely or Drizzle as the builder.** Rejected because it adds a dependency, a second schema description and a query path the plugins don't see.
- **A builder that ignores plugins, with a note in the docs.** Rejected because RLS often lets a user read every tenant they belong to, so a report would mix tenants without an error.
- **Refusing the builder when a scoping plugin is installed.** Rejected because most multi-tenant apps install one, and per-table scoping is possible.
- **Subqueries with a filter in place of each table.** Rejected because the same condition in `where` or `on` gives the planner the plain table.
- **A stream of `Result` values.** Rejected because every loop body would have to unwrap a row, and only the last one can fail.

## Consequences

A multi-tenant app writes joins and reports as the signed-in user with the scope its repositories have, and a search for `asService` finds every place without RLS. A new plugin hook that changes reads has to work per table reference. `$stats` and executor wrappers don't see `$sql` statements yet, and right and full joins, recursive and data-modifying `with` queries, `update ... from` and window helpers are left to `sql` fragments. Moving `createServer()` onto this client, and retiring the older entry points, is a separate decision.
