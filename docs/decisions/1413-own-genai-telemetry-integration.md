# 1413: Own GenAI telemetry integration

- Status: accepted
- Date: 2026-12-15
- Summary: `genAiTelemetry` emits the GenAI spans and metrics of release 0.1.0 with content off by default

## Context

Only tool calls had a `gen_ai.*` span. The docs sent apps to `@ai-sdk/otel` for
the rest. That package records prompts and answers unless every app turns it off,
pins one exact `ai` version, and has no token counters, no tenant and no
retrieval span.

## Decision

`better-supabase/otel` has an AI SDK telemetry integration of its own. Its event
types are structural, so the subpath does not need `ai`, and a type test checks
that the AI SDK accepts it. It sets a fixed list of attributes, so a new event
field cannot leak content. `captureContent` is `off`, `redacted` or `full`.
Errors record their type and never their message, because a provider error can
quote the prompt.

Names follow release 0.1.0 of the conventions, the version in
`SPEC_PINS.otelGenAi`. That release names one duration metric per operation and
one counter per token category.

## Alternatives considered

- Wrap `@ai-sdk/otel` with other defaults. Its version pin would decide which
  `ai` release an app can install.
- Emit the older `gen_ai.client.operation.duration` and
  `gen_ai.client.token.usage` as well. Two names for one number double the cost
  and the pinned release says not to.
- Put the tenant on metrics. Each tenant adds a time series to every metric, and
  the usage block already has usage per tenant.

## Consequences

An app registers `genAiTelemetry` or `@ai-sdk/otel`, not both. A new release of
the conventions can rename a metric, which is a breaking change for dashboards
and goes in a changeset.
