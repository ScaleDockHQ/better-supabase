# 1451: Declare record actions on state machines and execute them through run_action

- Status: accepted
- Date: 2026-12-17
- Summary: Extend state-machine declarations with `actions`, return `actions` from `status_state` and `status_states`, and execute them idempotently through `run_action`.

## Context

UI toolbars and agents need to know which actions a caller can run on a record
now, why a disabled action is blocked, and how to invoke an allowed action
safely with retries.

## Decision

Extend `blocks["state-machine"].options.machines.<name>` with an `actions` map
validated against `schemas/record-actions-v1.json`. Update `status_state` to
return the evaluated `actions` array, add `status_states` for batch reads, and
add `run_action` backed by `status_action_requests` for idempotent execution.

## Alternatives considered

Keeping button rules in application React code was rejected because agents and
MCP clients need the same allow and reason checks from the database.

## Consequences

State transitions, guards and UI affordances live in one declaration. Calling
`run_action` with the same key and different arguments raises
`ACTION_KEY_CONFLICT`.
