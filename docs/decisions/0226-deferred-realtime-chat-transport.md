# 0226: Realtime ChatTransport

- Status: rejected
- Date: 2026-11-03
- Summary: Realtime ChatTransport: rejected, streams resume over SSE through ADR 0220
- Decided: 2026-12-06

## Context

Chat could stream over Supabase Realtime instead of SSE. The reason to try it
was resuming a stream without Redis.

## Decision

We do not build a Realtime `ChatTransport`. ADR 0220 already resumes streams
without Redis: `postgresPublisher` and `postgresSubscriber` publish through
`realtime.send` on the server, and the client keeps the AI SDK's HTTP
transports (`assistantTransport` over `DefaultChatTransport`, and
`durableTransport` over `WorkflowChatTransport`).

## Consequences

A Realtime client transport would need its own topic design and subscriber
policies for no gain over 0220. Reopen this with a new ADR if the AI SDK ships a
non-HTTP `ChatTransport` contract, or if an app needs chat without a long-lived
HTTP response.
