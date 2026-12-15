# 1400: Hold MCP calls for an approval with URL elicitation and a bound state

- Status: accepted
- Date: 2026-12-15

## Context

An authorizer can answer `approval-required`. `createMcp` turned that into a
tool error and let the client resume with `params._meta.approval`, a key no MCP
client knows, so the flow worked only for clients written against
better-supabase. MCP 2026-07-28 has a standard way: a `tools/call` may return
an `InputRequiredResult` whose elicitation the client fulfils before it sends
the call again with the server's `requestState`. The specification tells
servers to treat that state as attacker-controlled.

The official SDK adapter (`better-supabase/mcp/sdk`) also let every tool
through: it read no permission, ignored an agent's `act.tools`, and reported no
decision. `createMcp` ignored `act.tools` too.

## Decision

`approval.elicitation` on `createMcp` and `createMcpAuth` answers a held call
with one URL elicitation and a `requestState`. `src/mcp/approval.ts` holds the
flow for both servers:

- The state is `v1.<payload>.<hmac>`. The payload holds the approval id, an
  expiry and a random id. The HMAC-SHA-256 also covers the server's resource,
  the caller, their tenant, the actor, the method, the tool and the arguments
  as canonical JSON, which are not in the payload. A state replayed for
  anything else does not verify, and the client learns nothing about the
  caller from it.
- A state that does not verify is refused and reported as a denied decision. An
  authentic state past its expiry is not used: the call runs as a first call,
  so the authorizer asks again.
- A valid state carries the approval id to the authorizer and decides nothing.
  Single use is the authorizer's, which spends the approval, or the `seen`
  hook's, because a stateless server has no place to record it.
- Callers without a user id, clients that do not declare `elicitation.url` and
  earlier protocol versions keep the `APPROVAL_REQUIRED` tool error.
- `_meta.approval` stays for one release.

The SDK adapter requires `permission` on every tool, decides it through the
server's authorizer, checks `act.tools`, reports to `onDecision`, filters
`tools/list` and answers a foreign Origin or Host with a JSON-RPC 403.
`permissions: "server"` leaves the permission to an authorization library that
wraps the server.

## Alternatives considered

- The SDK's `createRequestStateCodec`. It binds the state to a string we choose
  and would work for the SDK adapter, but `better-supabase/mcp` has no MCP
  dependency, and two formats for one flow are worse than one small module.
- An encrypted state. Nothing in the payload is secret: the client also gets
  the approval id in the URL.
- A form elicitation that asks the user to confirm in the client. The client
  would then decide the approval, and the person who asks would approve their
  own call.
- Arguments or a digest of them in the payload. Comparing them after the
  signature check is one more step to forget, and binding them into the HMAC
  gives the same guarantee.

## Consequences

Standard clients run the approval flow without code for better-supabase. A
server needs one more secret. Tools on the SDK adapter must declare a
permission, and an agent token without `act.tools` can call no MCP tool, as its
documentation already said. Revisit when MCP gives servers a way to finish a
held call without the client's retry.
