# 1448: Let only people decide tool approvals

- Status: accepted
- Date: 2026-12-16
- Summary: The assistant refuses an approval decision from an API key, an OAuth client, an agent or the service role

## Context

The chat route took an approval from whoever could call it. That was the signed-in
user in a browser. With AG-UI and Open Responses, agents and API keys call the
same assistant, and an agent could answer the question that was meant to stop it.

## Decision

`AssistantContext.actor` says who acts when it is not the user alone, and
`assistantActorOf(session)` reads it from the verified session. `decide` refuses
every decision when `actor` is a service or an agent, with 403
`ACTOR_APPROVAL_FORBIDDEN`. The protocol endpoints always set it.

Open Responses gets no way to decide at all. A response that needs an approval
ends as `incomplete`, and a person decides it in the app.

A tool output is accepted only for a call that was declared by the client. A new
message while an approval waits is refused, because it would drop the question.

## Alternatives considered

A permission for agents to approve would make the approval depend on a setting
that an admin can get wrong once for every tool.

## Consequences

The chat route keeps its behavior for an app that does not pass `actor`, and the
docs ask for it. An unattended client can't finish a run that needs an approval.
