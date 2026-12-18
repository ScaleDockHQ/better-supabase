# 1450: Define application operations once and project them to every transport

- Status: accepted
- Date: 2026-12-17
- Summary: Add `better-supabase/operations` with `defineOperation` and projections to Next.js Server Actions, HTTP Route Handlers, MCP tools and AI SDK tools.

## Context

Applications using better-supabase expose the same domain mutations across
Server Actions, HTTP routes, MCP servers and AI SDK tool sets. Repeating input
validation, permission checks, error mapping and idempotency keys at each
boundary causes drift between transports.

## Decision

Add the `better-supabase/operations` subpath (`src/operations/`) exporting
`defineOperation`, `defineOperations` and `blockOperations`. Each entry carries
its input and output Standard Schemas, permission key, idempotency flag, raised
error codes and handler. Transport adapters (`better-supabase/next`,
`better-supabase/server`, `better-supabase/mcp` and `better-supabase/ai-sdk`)
project a registry without adding runtime dependencies to the core.

## Alternatives considered

Generating transport wrappers from SQL comments alone was rejected because
application operations often compose multiple blocks or external services.

## Consequences

Applications declare an action once and inspect the full list with
`better-supabase config operations`. Adding a new transport only requires one
projection function.
