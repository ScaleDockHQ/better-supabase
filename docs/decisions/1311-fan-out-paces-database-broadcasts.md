# 1311: Pace fan-out broadcasts from the database under the project's message rate

- Status: accepted
- Date: 2026-12-08
- Summary: `fanOut` with a transport sends through `broadcast_many` at 40 messages a second, under the project message rate

## Context

`topic.fanOut` sent one HTTP request per subscriber through realtime-js
`httpSend`. Realtime's REST batch route takes up to 100 messages per request,
but realtime-js has no method for it, and the library makes no hand-written
calls to Supabase services. `realtime.send()` in Postgres stores a broadcast in
13 to 25 microseconds and Realtime delivers it from the replication stream.

Realtime counts every message once when it arrives and once for each
subscriber it reaches against the project's `max_events_per_second` (100 on the
Free plan, in the server's default and on the local stack), as an average over
twelve five-second buckets. Past it, Realtime drops every broadcast of the
project, not only the sender's, until the average falls. Measured on a local
stack with one socket joined to 100 topics: 3,000 messages at 40 a second all
arrived in 75 s; 3,000 at 100 a second lost 1,500 and delivery stopped after
24 s; 20,000 in one statement after a quiet minute arrived in 3.8 s, but two
sends of 1,000 in the next ten seconds lost all of theirs. Sent back to back
after other traffic, the same 20,000 lost 88 percent.

## Decision

The realtime-tables module adds `better_supabase.broadcast_many(messages jsonb)`,
which checks every message's topic and event and then calls `realtime.send()`
for the batch in one statement. It runs as the caller and only `service_role`
may execute it. `fanOut` uses it when the call passes a `transport`
(`sqlTransport` or `rpcTransport`), in batches of `batch.size` messages (40 by
default) with `batch.pauseMs` between them (1,000 by default), so a fan-out stays
under 100 events a second with one subscriber per topic. Without a transport it
sends over HTTP as before.

## Alternatives considered

- The REST batch route: a hand-written HTTP call to Realtime, which the library
  does not make. It waits for a realtime-js method.
- No pacing, one statement for the whole list: fast for the sender, but a burst
  above the rate drops the whole project's broadcasts for up to a minute.
- A rate in messages per second instead of size and pause: the same effect with
  a less direct mapping to statements; size and pause also say how large each
  statement is.

## Consequences

A fan-out to 10,000 subscribers takes about 250 s at the default. Apps on a plan
with a higher limit raise `batch.size`. If Realtime stops counting deliveries
against the ingress limit, or exposes the limit to clients, revisit the default.
