# 1469: One prompt cache option and composable turn blocks

- Status: accepted
- Date: 2026-12-28
- Summary: `promptCache` is one option on the gateway builder, the assistant, the durable chat and the agent runtimes, backed by byte-stable history; `durableTurn` and `durableChat` are compositions of turn blocks that write through a `TurnStore` contract

## Context

An app built on the AI entry measured its prompt cache and found it read on a
small share of turns. The causes were all in how a prompt is assembled, not in
the provider:

- Anthropic caches the prefix in the order tools, system, messages. A tool
  added during a conversation changed the order of the tool list, the memory
  was appended to the instructions string, and old messages were pruned on
  every step, so the prefix differed from one call to the next.
- A stored message came back from `jsonb` with its keys in another order than
  the model wrote them.
- Each entry point had its own way to set the gateway's caching options, and
  five gateway builders (`gatewayOptions`, `governedGatewayOptions`,
  `downgradedGatewayOptions`, `byokOptions`, `tenantGatewayOptions`) could not
  be combined without knowing their order.

The same app could not use `durableTurn` for its specialist agents and its
workflow agent node. It rebuilt four parts by hand: the handshake that says
which workflow run owns a chat's stream, the race between a stop and the work
it stops, the snapshot of a partial answer, and the tool set on the workflow
side of the step boundary. `durableTurn` had these parts inside one function.
The cost helpers existed twice, as `usageOf` and as the `gatewayCost*` family,
with different fields.

## Decision

### Prompt cache

`promptCache` (`true` or `{ caching, sessionId, toolOrder, markers }`) is one
option on `gatewayOptions`, `createAssistant`, `durableChat`,
`createAgentRuntime` and `createWorkflowAgentRuntime`. `caching` defaults to
the gateway's `"auto"`, `sessionId` to `chat:<chat id>`, and `markers` put
`cacheControl` on the last pinned tool and the first system message. Tools
outside `toolOrder` follow the pinned ones by name and are never moved.

The fields are the ones the installed `@ai-sdk/gateway` 4.0.181 and `ai`
7.1.21 type. `cacheAnchorMessageIndex` is in neither and is left out.

The history is made byte stable:

- `instructions` are system messages. The app's static text is the first one,
  and `withMemory` returns the memory as its own message.
- `native` is stored as `json`, and the chat keeps a summary of its older
  messages (`summary`, `summary_through_id`, `set_ai_chat_summary`). Both
  are SQL module version 11 of `ai-chat`.
- The assistant summarizes at a threshold (`summary.afterMessages`), and the
  agent runtime compacts at a threshold (`compact.afterInputTokens`,
  `createCompactor`). Between thresholds the prefix is the same.
- `appendContextMessage` adds per-turn context at the end of the
  conversation, only when its digest changed.

`better-supabase/testing` has `expectStablePromptPrefix` for the bytes and
`expectCacheReuse` for the provider's own counts.

### Turn blocks

`better-supabase/ai-sdk/workflow` exports the parts of a turn: `startTurn`,
`claimTurn`, `stopSignal`, `streamTurn`, `persistStep`, `settleTurn`,
`awaitApprovals` and `turnInbox`. `durableTurn` is a composition of them and
`durableChat` starts it. They write through `TurnStore` (`apiVersion: 1`,
`src/ai-sdk/turn-store.ts`), which the AI chat block implements with
`aiChatTurnStore` and an inbox conversation with `inboxTurnStore`.

- Ownership: the route claims the stream, and the workflow's first step
  repeats the claim with its run id. The database records the id and answers
  `stop_requested` when the user stopped in between. `runs.attach` is no
  longer part of the path.
- Stop: `stopSignal` turns the stop hook into an abort signal and a `race`
  that answers `{ stopped }` without a rejection. A stop during an approval
  wait denies what is pending.
- Cost: each pass releases its own run with the usage of the steps that
  finished, also when the pass threw.
- Resume: `durableChat.resume` calls `resumeUIStreamResponse` and falls back
  to the stream store.
- Tools: `toolManifest` and `rebuildTools` carry a tool set across the step
  boundary as plain JSON, with description functions resolved and the same
  bytes for the same tools. `meteredStep` records one model call's cost
  under an idempotency key.

The blocks import no Node built-in and no schema library, so a
`"use workflow"` function can import them.

### One usage set and one gateway builder

`usageOf`, `usageEntries`, `runRelease` and `costBackfill` replace the
`gatewayCost*` functions. `gatewayOptions({ context, options, keys,
promptCache, downgrade, policy })` replaces the five builders and applies its
parts in a fixed order, with the policy last. With a `policy` it returns a
`Result`.

## Alternatives considered

- Keep the five builders and add a sixth for caching. The order in which they
  are combined decides whether a policy holds, and only one function can
  guarantee it.
- Make `durableTurn` configurable enough for every turn. Each new consumer
  needed another option, and the specialist and agent-node turns differ in
  which parts they use, not in settings.
- Store the tool manifest with the deprecated `title` and `needsApproval`
  fields of a tool. The repository lints deprecated API, and AI SDK 7 decides
  approval with the agent's `toolApproval`, so the manifest carries `metadata`
  and a fixed approval status that `rebuildTools` returns as `toolApproval`.
- Add `compact` to the workflow agent runtime. Its `prepareStep` holds the
  provider prompt and runs in workflow context; `createCompactor` in the
  app's own `prepareStep` does the same without a second code path.
- Keep `jsonb` and sort keys on read. The order the model wrote is not the
  sorted order, so only `json` returns the same bytes.

## Consequences

- Breaking for apps that call the removed builders, the `gatewayCost*`
  functions, `durableSteps`, or `withMemory(instructions, ...)`, and for
  `compact` without `afterInputTokens`. The 0.128 to 0.129 upgrade step lists
  each one.
- `ai-chat` moves to SQL module version 11. A `native` value written before
  the change keeps the key order `jsonb` gave it.
- EU organizations are served through Vertex only, where cache reads were
  measured to miss at random. The option makes a hit possible and cannot
  force one.
- A tool whose approval depends on the call stays a function in the
  workflow; the manifest only carries a fixed status.
- eve stays at 1.29.0: 1.30.0 was under `minimumReleaseAge` on the day of this
  record (ADR 1291).
