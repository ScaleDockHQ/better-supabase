# 1457: Run harness chats as durable HarnessAgent v2 sessions on the Supabase World

- Status: accepted
- Date: 2026-12-18

## Context

`@ai-sdk/harness` 2 adds the `HarnessV2` adapter contract, and the 2.x
adapters (`@ai-sdk/harness-claude-code` and others) implement only it. A
`HarnessV2` session is three ids, `{ sessionId, sandboxId, runId }`, with no
`detach()` or `experimental_steerTurn()`. Given `world` and `id`, the agent is
durable: the World holds each session's log and stream, a background drive
continues a turn after a crash, and `agent.steer()`, `agent.cancel()` and
`agent.readStream()` work from any process. The World encrypts session data
with `getEncryptionKeyForRun()`.

ADR 1157 built that by hand on harness 1: a lock per turn, a resume state
sealed with `harnessStateCipher`, and steering messages polled from the chat
every second. The Supabase World (`better-supabase/workflow-sdk/world`)
already implements the World protocol the harness calls (runs, events,
streams, queue, `registerHandler`, `registerRoute`, Vault encryption keys).

## Decision

`harnessRoute` takes only a durable agent and throws for one without `id` and
a `world`. The session row's `resume_state` keeps the three ids, plain, as
`{ v: 2, sessionId, sandboxId, runId }`; no SQL changes. The route returns
`respond` (a turn, still behind the session lock, so a second turn gets 409),
`reconnect` (`readStream` for `useChat({ resume: true })`, gated on the row's
`active` status), `steer` (`agent.steer`, then the message is kept in the chat
through `SteeringLog`) and `cancel` (`agent.cancel`). `harnessStateCipher`,
`steerRoute` and the polling mailbox are removed.

`vercelSandboxes().getSandboxSession` resolves a chat's sandbox by name, so a
background drive, which has no request, reaches it; the registry row is
touched while it runs.

The docs name the Supabase World as the agent's World. Its `poll` and
`vercel-queue` deliveries route the harness queue (`__harnessagent_wkf_workflow_*`)
to the registered handler or route. `pg_net` posts every message to the one
flow URL in Vault, so durable harness agents need `poll` or `vercel-queue`.

## Alternatives considered

Keeping a non-durable mode with `exportCheckpoint()` sealed by the cipher: an
`InMemoryWorld` session lives in one process, so steering from another
request still needs the poll loop, and a crash loses the turn. Rejected; the
Supabase World gives durability on the database the app already has.

A `run_id` column on the session table: the ids are the harness's own state,
which `resume_state` already holds, so it would only add a migration.

## Consequences

Steering is immediate and works across instances. Apps on harness 1 adapters
move to the 2.x adapter and start new sessions (v1 sessions don't resume). A
per-prefix flow URL in the `workflow-sdk` module would let `pg_net` deliver
harness jobs; revisit if an app needs it. This supersedes ADR 1157.
