# 1401: Answer every request that depends on the caller the same way

- Status: accepted
- Date: 2026-12-15

## Context

The server adapters answered errors as Problem Details, but generated routes,
webhook receivers and a few handlers outside them wrote plain text or
`{ error }`. Their data answers carried no `Cache-Control`, so a cache could
apply its own rules to rows that depend on the session. Problem `type` URIs led
nowhere, timestamps went out in the form Postgres prints, and the replica pin
cookie could be set by another subdomain.

## Decision

- An HTTP error is `application/problem+json`, also outside the adapters. A
  protocol that defines its own error body keeps it: SCIM, RFC 8935 push
  delivery, Supabase Auth hooks, JSON-RPC, NestJS exceptions and eve's auth
  rejection.
- A validation problem carries `errors` with `detail` and a JSON Pointer, as
  RFC 9457 shows, next to `issues`, which holds the Standard Schema paths.
- `respond` in `src/server/respond.ts` sends `Cache-Control: private, no-store`
  with data and errors. A returned `Response` is the handler's own.
- `respond` writes a whole UTC timestamp with `Z`. It matches only the exact
  form Postgres prints, and it changes no other string.
- The replica pin cookie is `__Host-bsb-primary-until`.
- `/problems/<type>` on the marketing site redirects to one docs page that lists
  the types from the source, so a new code gets an entry without another step.

## Alternatives considered

- One docs page per problem type. There are hundreds, most need one sentence,
  and an anchor is as good a target for a `type` URI.
- `no-cache` with an ETag for data. A shared cache may then keep another user's
  rows, and only the resources compute an ETag.
- A read of the old cookie name during a transition. The pin lives for seconds.
- Parsing every string as a date to normalize it. That would change text that
  looks like a date, and it costs more on large lists.

## Consequences

A client reads one error shape. An answer that may be cached needs an explicit
`Response`. Clients that compared timestamps as text see another suffix once.
A row that holds text in exactly the Postgres timestamp form is rewritten too,
which names the same instant.
