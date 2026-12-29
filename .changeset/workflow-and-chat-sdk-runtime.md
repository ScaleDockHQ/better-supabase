---
"better-supabase": minor
---

Breaking: the Workflow SDK and Chat SDK integrations close eight gaps and drop the chat scheduler, and the AI SDK entry gets one prompt cache option, one gateway builder, one usage set and composable turn blocks.

Workflow SDK (`better-supabase/workflow-sdk` and the Supabase World):

- A run key belongs to a tenant. `startOnce` in one tenant no longer returns the run another tenant started with the same key. `WorkflowRunKeys.claim`, `set` and `release` and `runForKey` take the tenant, and the `workflow-sdk` SQL module is at version 12.
- `wakeOnApproval` throws `ApprovalWakeMissedError` when a request decided in the last 30 seconds (`retryMissedForMs`) has no hook yet, so the outbox delivers the event again instead of acknowledging a wake nobody received. `ApprovalOutcomeEvent.createdAt` is required, and `waitForApproval` takes `decided` to read a decision made before its hook existed.
- `cancelRuns` and `cancelTenantRuns` share one result, `{ cancelled, settled, failed }`, return a `Result`, use the World's `cancelMany` when it has one, and take `mirror` to record the runs as `cancelled` in the `workflows` module. `CancelTenantRunsResult` is gone.
- `startFor` with a `hook` repeats a start the World could not confirm (`WorkflowStartError`) with the same token, three times at most. `startOnce` rejects for a bad option instead of throwing when called.
- The Supabase World runs its start-up checks once, on the first queued message, so they also run when nothing calls `world.start()`. With a `pool` it reads the pooler mode from the pool's options, and throws when they name no connection string and no port unless you set `connection`.
- `startForThread` starts at most one run per thread and returns the running one otherwise, `threadRun` finds it, and `resumeThreadHook` resumes a hook of it, such as the stop hook of a durable turn. `threadRunToken` is the hook token they share.
- `better-supabase/workflow-sdk/world` no longer exports the World's internals: `deriveRunKey`, `parseKeyRing`, `parseMasterKey`, `RingKey`, `ringKeyFor`, `runCreatedAt`, `signDelivery`, `verifyDelivery`, `isServerless` and `resolveFlowUrl`. `usesTransactionPooler` stays in `better-supabase/postgres`.
- The tested `eve` range starts at 1.29.0 (`>=1.29.0 <2`).

Chat SDK (`better-supabase/chat-sdk`):

- `chatWebhookPipeline` stores a delivery without an `externalId` under a hash of the adapter and the body, so a platform retry is handled once.
- `deliver` never posts a reply twice when the bookkeeping fails after the platform accepted the post. It skips a reply that is already `sent`, `delivered` or `read`, and calls `onUnrecorded` when the post could not be recorded.
- The inbox adapter's `stream` posts the text it has when the source throws, with `metadata.stream_interrupted`, then rethrows the source's error. With a stream store it used to post the partial text as a complete reply and resolve.
- `stateScheduler`, `scheduledAdapter`, their types, `maintain`'s `scheduled` option and `posted` count are gone. Post later with a delayed queue job or a workflow `sleep`.
- `withThreadLease` and `acquireThreadLease` hold a thread for one answer at a time: they wait up to `waitMs`, renew and release, and fail with `ThreadLeaseBusyError` or `ThreadLeaseLostError`.
- `stopOnAction` wires a stop button (`INBOX_STOP_ACTION`) to your stop function, and the inbox adapter takes `onStop`.
- `inboxTurnStore` implements the `TurnStore` contract of `better-supabase/ai-sdk` over an inbox conversation, so a durable turn claims the conversation's stream, posts its answer once per message id and releases the stream.
- `whatsappReplyState` reads whether the 24-hour window is `open`, needs a `template` or is `closed`, and `WHATSAPP_WINDOW_MS` is the window. Both come with `whatsappWindowOpen` from the WhatsApp helpers.
- `inboxTurnStop` stops the turn of an inbox thread from a stop button: it resumes the run's stop hook, and a stop that arrives before the turn claimed the conversation comes back from `inboxTurnStore({ stops })` as `stopRequested`. `resumeThreadHook` resolves to `{ runId, resumed }`, so a caller can tell a run without its hook from a thread without a run.
- `inboxTurnStore({ edit: false })` keeps the first post of an answer, for a channel that cannot edit a sent message.
- Posts that `stateScheduler` still holds are not moved and never go out after the upgrade. Let them go out on the old release, or re-create them as delayed queue jobs; the upgrade guide has the steps.

AI SDK (`better-supabase/ai-sdk` and its subpaths):

- Breaking: `gatewayOptions({ context, options, keys, promptCache, downgrade, policy })` is the one gateway builder. `governedGatewayOptions`, `downgradedGatewayOptions`, `byokOptions` and `tenantGatewayOptions` are gone, and `gatewayOptions` no longer takes the context as its first argument. With a `policy` it returns a `Result`.
- Breaking: `usageOf`, `usageEntries`, `runRelease` and `costBackfill` are the one usage and cost set. `gatewayCostOf`, `gatewayCostEntries`, `gatewayRunRelease`, `gatewayCostBackfill`, `costUsage` and the `GatewayCost*` types are gone. `usageEntries` writes `ai.cost` and `ai.market_cost` (`COST_METERS`) without a `meters.cost` name.
- Breaking: the cost of a run is the sum of all its steps. `usageOf` reads `usage` and `steps` instead of `finalStep`, `totalUsage` and `providerMetadata`, and the results of `createAssistant` runs and generation routes carry `steps`. `usageEntries` also writes the cache read, cache write and reasoning token meters.
- Breaking: the payload of `costBackfill` is `{ generationIds, runId, organizationId }`, and `onGiveUp` gets a list of ids.
- Breaking: `createWorkflowAgentRuntime` needs `check`, a `"use step"` function that calls `workflowAgentCheck`, so a replay reads the recorded answer instead of asking the authorizer again. `durableTurn` needs `sleep` for the deadline of an approval wait, seven days by default, after which pending approvals are denied.
- Breaking: `Assistant.prepare` claims the chat before it stores the user message and returns `streamId`, `runId`, `messageId` and `displaced`. `generateId` on `durableChat` is gone.
- Breaking: `mergeGatewayPolicies` returns an error when the app and the organization pin different regions.
- A cached answer reports no usage, cost or generation id. A flagged message whose moderation record can't be written stops the turn.
- `promptCache` is one option on `gatewayOptions`, `createAssistant`, `durableChat`, `createAgentRuntime` and `createWorkflowAgentRuntime`: the gateway's `caching`, a `sessionId` from the chat id, a pinned `toolOrder`, and markers on the last pinned tool and the first system message. `markTools`, `systemMessages`, `cacheMarker` and `resolvePromptCache` do the same for your own `streamText` call.
- Breaking: `withMemory(memory, organizationId)` returns the memory as system messages instead of appending it to an instructions string, and `createAgentRuntime` sends the app's `instructions` and the agent's own as two system messages.
- Breaking: `compact` on `createAgentRuntime` needs `afterInputTokens` and prunes once at that threshold instead of on every step. `createCompactor` is the same as a `prepareStep` helper.
- `createAssistant({ summary })` summarizes a long chat at a threshold and keeps the summary on the chat (`chats.setSummary`), and `appendContextMessage` adds per-turn context only when its digest changed.
- The `ai-chat` SQL module is at version 11: `ai_messages.native` is `json` so a stored message keeps its key order, `ai_chats` has `summary` and `summary_through_id`, and a workflow's claim of a stream records its run id and answers `stop_requested`.
- The turn blocks `startTurn`, `claimTurn`, `stopSignal`, `streamTurn`, `persistStep`, `settleTurn`, `awaitApprovals` and `turnInbox` compose a durable turn of your own. They write through the `TurnStore` contract, which `aiChatTurnStore` implements on the AI chat block.
- Breaking: the step function of `durableTurn` follows `TurnStore`. The steps are `claim`, `save`, `requestApprovals`, `decisions`, `expireApprovals` and `release`, their inputs name the chat `threadId`, and `durableSteps`, `saveMessagesStep` and the `DurableStep*` types are gone (`aiChatTurnStore` and the `TurnStep*` types replace them). `DurableTurnResult` has `owned`.
- `durableTurn` claims the chat for its workflow run in its first step, releases each pass with its own cost, takes `persistSteps`, and hands the agent an `inbox`. `durableChat` has `steer(id, text, context)` and resumes through `resumeUIStreamResponse` with the stream store as the fallback.
- `createWorkflowAgentRuntime` takes `prepareCall`, `prepareStep`, `telemetry`, `promptCache` and `settings`.
- `toolManifest` and `rebuildTools` carry a tool set across the step boundary as plain JSON, and `meteredStep` records the cost of one model call under an idempotency key. `meterUsage` records the usage `streamTurn` returns for an agent without a chat, and `stopSignal` also takes an `AbortSignal`.
- `better-supabase/testing` has `expectCacheReuse`, `expectStablePromptPrefix` and `promptPrefixDifference`.
- The library is built and tested with `ai` 7.1.21, `@ai-sdk/gateway` 4.0.181 and `@ai-sdk/workflow` 2.0.143.
- `cacheMiddleware` keys a call by the gateway options that choose what may answer (`models`, `only`, `order`, `inferenceRegion` and the rest) and leaves out only `user`, `tags`, `quotaEntityId`, `sessionId`, `sessionAffinity` and `caching`. An organization pinned to a region no longer shares an entry with a call that has another pin or none. Entries written with routing options are read again after their next write.

Run `better-supabase upgrade`, then generate and apply a migration.
