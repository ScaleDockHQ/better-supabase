# 1309: Generated SQL sends HTTP only through better_supabase.http_post

- Status: accepted
- Date: 2026-12-08
- Summary: Generated SQL sends HTTP only through `better_supabase.http_post`, which checks headers, the URL, the timeout and the backlog

## Context

Five generated callers queued requests with `net.http_post` directly: the
queue tick (`src/sql/modules/queue.ts`), the Workflow SDK delivery
(`src/sql/modules/workflow-sdk.ts`), the cache notification trigger
(`src/sql/cache-notify.ts`) and the two embedding drains
(`src/sql/auto-embeddings.ts`, `src/sql/modules/knowledge.ts`). Each built its
own headers and chose its own timeout, and three of them named
`net.http_post` directly, so they failed to install or failed every write
without pg_net.

pg_net 0.20.4, which the platform and the local stack ship, has properties no
caller handled:

- A queued row whose `headers` is not a JSON object makes the worker fail on
  `jsonb_each_text` and restart once a second until the row is deleted, with
  every later request stuck behind it. `net.http_get` accepts such a value.
- The worker sends `pg_net.batch_size` requests (200 by default), then sleeps a
  second. A burst of 2,000 requests waits 9.2 seconds, and one slow request
  delays every request behind it by up to its timeout.
- Responses stay in `net._http_response` until the TTL (6 hours), and the TTL
  cleanup runs only while the worker is awake. Any role can read them.
- There is no guard against private addresses, and redirects are followed.
- pg_net PR #303 (planned 0.21.0) drops the five-argument `net.http_post` that
  two callers resolved with `to_regprocedure`.

## Decision

The prelude defines `better_supabase.http_post(url, body, headers, timeout_ms,
source, signing_secret, signing_id, max_wait_seconds, skip_on_reject)` when a
module file calls it, and `cacheInvalidationSql` and `renderAutoEmbedding`
include it in their own SQL (`src/sql/http-post.ts`). All five callers use it.
Before anything reaches `net.http_request_queue` it refuses:

- headers that are not a JSON object of string values with token names and no
  line breaks, whether written in the SQL or read at run time from Vault or a
  setting;
- a missing timeout (the argument has no default) or one outside 1 to 60,000
  ms;
- a URL that `publicUrl({ resolve: false })` refuses: not HTTPS, credentials, a
  local name, a private address literal, or a host that ends in a number but is
  not a dotted decimal IPv4 address (curl reads `127.1` as an address). The
  Vault secret `bsb_http_allow_hosts` lists hosts that skip the policy, as
  `allowHosts` does. The URLs come from Vault at run time, so the check runs at
  send time, not at generation time;
- a request that would wait longer than `max_wait_seconds` behind the queue, at
  `pg_net.batch_size` requests a second;
- a database without pg_net, which it finds by name in `pg_proc` and calls with
  named arguments.

With `skip_on_reject` it returns null and raises a warning instead, for a
trigger that must not fail the write. With `signing_secret` it adds the
`x-bsb-signature` header the Workflow SDK delivery already used. It records its
request ids in `better_supabase.http_requests` and deletes their response rows:
successful ones on the next send, failed ones after an hour so doctor BS242
still sees them. `better_supabase.http_response(id)` reads and deletes one.

Per caller: the queue tick keeps 55 seconds (the drain route runs for up to a
minute and the tick comes every minute) and skips on a backlog of 30 seconds;
the Workflow SDK delivery keeps its `timeout` option (30 seconds by default),
now capped at 60 seconds, claims no more jobs than fit in one second, and checks
the flow URL before it claims; the cache trigger and both embedding drains
keep pg_net's own 5,000 ms default, which they used implicitly. The embedding
drains read nothing while pg_net holds more than 10 seconds of requests.

## Alternatives considered

- A SQL module of its own that the callers require. A new module renumbers
  module files and adds a block to every catalog; the prelude already holds the
  helpers several modules share and adds them only when a file calls one.
- Validate URLs when the Vault secret is written. Vault has no write hook, and
  an app can write the secret with plain SQL, so the check has to run on send.
- Space the sends over time with `pg_sleep`. pg_net reads its queue only after
  the transaction commits, so sleeping inside it paces nothing and holds locks.
- Keep the bearer tokens and switch every caller to HMAC. The routes that
  receive the tick, the cache notification and the embedding batch check a
  bearer token; signing them needs receiving code in each. The option is there
  for each caller to adopt.

## Consequences

A local stack now needs `bsb_http_allow_hosts` (for example `127.0.0.1`) before
a caller sends to a plain HTTP listener on the host, and an existing install
that points a caller at a private or plain HTTP URL stops sending until the
host is listed. A public host name that resolves or redirects to a private
address still passes, because SQL has no resolver and pg_net follows
redirects; route through an egress proxy when that matters. Revisit the named
lookup when pg_net 0.21.0 ships, and the header check when pg_net validates
headers itself.
