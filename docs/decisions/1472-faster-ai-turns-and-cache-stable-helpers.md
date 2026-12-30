# 1472: Faster AI turns, cursor stream snapshots and cache-stable helpers

- Status: accepted
- Date: 2026-12-30
- Summary: Overlap assistant turn reads and tool loading, cache agent model checks per model, batch tool approval writes in ai-chat SQL module version 12, add cursor-based workflow stream snapshots and alreadyClaimed support, and export gateway speed/region, message stability and agentTurnSettings helpers

## Context

Production multi-step AI turns paid avoidable latency and repeated work across
five areas:

1. `createAssistant` awaited `chats.get` before `models.allowed`, and awaited
   `summarizedHistory` before `options.tools`. It also accepted
   `promptCache.markers` without wiring markers to `args.tools`.
2. `createAgentRuntime` ran `authorizeModel` on every `prepareStep` call,
   hitting `models.allowed` on every tool-loop step even when the model id did
   not change.
3. `aiChatTurnStore.requestApprovals` recorded multiple waiting tool calls in a
   sequential loop of `record_ai_tool_approval` RPCs.
4. `durableTurn` always ran a second `claimTurn` step even when the caller
   already claimed the stream, required a `TurnStep` wrapper instead of
   accepting a custom `TurnStore`, and passed all segment stream ids to `save`
   so each settle reread earlier World streams from index 0.
5. Apps building direct `streamText` or agent turns without an `agents` block
   row had to maintain local copies of gateway speed and region mapping,
   standalone `sessionId` options, core-tool cache-marked turn settings,
   interrupted tool-call settling and deterministic JSON key ordering for
   `jsonb` histories.

## Decision

1. **Assistant turn parallelization and cache markers.** `assistant-turn.ts`
   splits request and policy checks into `assistant-checks.ts` and overlaps
   `chats.get` with `models.allowed(context.organizationId)` (falling back only
   if a loaded chat belongs to another tenant). `turnOf` overlaps
   `summarizedHistory` with `options.tools`, applies `markTools` using the
   resolved `promptCache` (exposing `args.tools` and `args.promptCache`), and
   runs `settleInterruptedToolCalls` and `withStableToolInputs` around message
   conversion.
2. **Per-model authorization caching.** `agentRuntimeParts` caches successful
   `checkModel` promises per `modelId` for the runtime, matching
   `createWorkflowAgentRuntime`. `createAgentRuntime` also checks any model
   swapped in by a user `prepareStep`.
3. **Batch approval recording (`ai-chat` version 12).** `ai-chat-extras.ts`
   adds `record_ai_tool_approvals(chat uuid, approvals jsonb)` for the service
   role, calling `record_ai_tool_approval` per item in one transaction. The
   client exposes `approvals.requestAll`, and `aiChatTurnStore.requestApprovals`
   uses it when recording multiple requests, falling back to single-item
   `approvals.request` calls when a v11 database responds with `not_found`.
4. **Cursor stream snapshots, `alreadyClaimed` and custom `TurnStore`.**
   `stream-snapshot.ts` exports `readStreamFromCursor`,
   `collectExtrasFromParts` and `collectStreamSnapshot`. `TurnSaveInput` and
   `SettleTurnInput` accept pre-collected `extras`, `parts` and
   `streams.cursors` so `aiChatTurnStore.save` skips rereading earlier World
   streams. `claimTurn`, `durableTurn` and `durableChat` accept
   `alreadyClaimed` to skip the second claim step. `durableTurn` also accepts
   a custom `store: TurnStore<MESSAGE>` (with `formatMessage` for custom
   message types) and `collectExtras`. `server.ts` splits control handlers into
   `server-control.ts` and `messages.ts` splits part mappers and stability
   helpers into `message-parts.ts` and `message-stability.ts`.
5. **Gateway, message stability and turn-settings exports.**
   `GatewayProviderOptions` adds `speed`, `allowFallbackFromFast` and
   `serviceTier: "fast"`. `gatewayOptions` accepts `speed`,
   `allowFallbackFromFast`, `inferenceRegion` (shorthand or structured via
   `toGatewayInferenceRegion`) and standalone `sessionId` without forcing
   `caching: "auto"`. `better-supabase/ai-sdk` exports
   `settleInterruptedToolCalls`, `withStableToolInputs` and `agentTurnSettings`
   (also exported from `better-supabase/ai-sdk/agents`).

## Alternatives considered

- **Always skipping `claimTurn` in `durableChat`.** Skipping `claimTurn` by
  default would leave `ai_runs.external_run_id` unset unless the route made a
  separate `attach` call, which would keep the same database round-trip count
  and break `stop` and `resume` when unattached. Making `alreadyClaimed` opt-in
  preserves default safety while giving custom stores and pre-attached routes
  zero-overhead reuse.
- **Caching failed `authorizeModel` checks.** Caching a rejected promise would
  pin transient database failures for the rest of a runtime; only successful
  checks stay cached.

## Consequences

- `createAssistant` turns overlap `chats.get` with `models.allowed` (reducing
  sequential DB waves from 7 to 6 on a standard turn, and overlapping summary
  and async tool loading).
- Multi-step `createAgentRuntime` runs call `authorizeModel` once per distinct
  model id instead of once per step.
- Recording N tool approvals in a durable turn takes 1 database round trip on
  `ai-chat` v12 instead of N sequential calls, and `alreadyClaimed` saves 1
  claim round trip per turn.
- Upgrading existing databases to `ai-chat` v12 adds
  `record_ai_tool_approvals` with no table changes.
