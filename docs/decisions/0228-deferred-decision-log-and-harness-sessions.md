# 0228: Decision log and harness session store

- Status: superseded for harness sessions by [1157](1157-harness-route-and-steering.md); the decision log is rejected
- Date: 2026-11-03
- Summary: Decision log and harness session store: sessions superseded by ADR 1157, the decision log rejected
- Decided: 2026-12-06

## Context

Agents could keep a log of decisions and a store for harness sessions.

## Decision

The harness session store shipped: `AiHarnessSessions` on the ai-chat harness
table, with sealed resume state from `harnessRoute` (ADR 1157), and eve sessions
are projected into `workflow.eve_sessions` (ADR 1098).

We do not build a separate decision log. The decision was never specified, and
tool approvals already record what an agent was allowed to do
(`ai_tool_approvals` with `decision`, `decided_by` and `decided_at`).

## Consequences

An audit of agent decisions that are not tool calls needs its own ADR with the
requirement that drives it.
