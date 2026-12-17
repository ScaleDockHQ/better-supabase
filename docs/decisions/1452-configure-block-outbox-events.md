# 1452: Configure block outbox events with payload style, rename, mute and deterministic keys

- Status: accepted
- Date: 2026-12-17
- Summary: Add `blocks.<name>.events` for payload style, renaming and muting, and generate deterministic event keys.

## Context

Applications adopting blocks often have existing event naming conventions,
consumers that expect row payloads instead of envelopes, or high-volume events
they want to mute without editing generated SQL.

## Decision

Add `events` configuration (`payload`, `style`, `rename`, `off`) on block
configs (`src/config/events.ts`) and emit deterministic outbox keys derived
from the entity, action and event identifier.

## Alternatives considered

Transforming events in an external relay worker was rejected because muting and
renaming at emit time avoids writing unused rows to the outbox table.

## Consequences

Event keys change format in 0.115.0 (documented in the upgrade notes). Existing
consumers should treat pre-upgrade keys as opaque strings.
