---
from: "0.128"
to: "0.129"
breaking:
  workflow-and-chat-sdk-runtime: "Run keys belong to a tenant, cancelling runs returns one result shape, the chat scheduler is gone, and the AI entry has one gateway builder, one usage set and a new durable step contract."
  knowledge-search-gaps: "A knowledge search needs an audience, text search matches any term of a question, and knowledge_search and create_knowledge_collection have longer signatures."
codemods: []
---

# 0.128 to 0.129

## workflow-and-chat-sdk-runtime

For apps that import `better-supabase/workflow-sdk`,
`better-supabase/workflow-sdk/world`, `better-supabase/chat-sdk` or
`better-supabase/ai-sdk` and its subpaths. The type
checker finds every change below except the ones marked "behaviour".

The `workflow-sdk` SQL module moves to version 12, so run
`better-supabase upgrade`, then generate and apply a migration. The step adds
`tenant_id` to `workflow.workflow_run_keys`, fills it from each key's run and
drops the run key functions without a tenant. Deploy the migration and the new
release together: the old release calls the dropped functions.

The `ai-chat` SQL module moves to version 11 in the same upgrade. The step
changes `ai_messages.native` from `jsonb` to `json` and adds `summary` and
`summary_through_id` to `ai_chats`. A `native` value written before the
upgrade keeps the key order `jsonb` gave it.

### Run keys

Search for `runForKey` and `runKeys.`.

| Before                    | Now                                 |
| ------------------------- | ----------------------------------- |
| `runForKey(key, world)`   | `runForKey(key, world, tenantId)`   |
| `runKeys.claim(key)`      | `runKeys.claim(key, tenantId)`      |
| `runKeys.set(key, runId)` | `runKeys.set(key, runId, tenantId)` |
| `runKeys.release(key)`    | `runKeys.release(key, tenantId)`    |

Pass `undefined` for a start without a tenant. `startOnce` passes the
context's tenant itself.

### Cancelling runs

Search for `cancelRuns` and `cancelTenantRuns`. Both return a `Result` with
`{ cancelled, settled, failed }`: `cancelled` and `settled` are run ids, and
`failed` is a list of `{ runId, error }`.

```ts
// Before
const { cancelled, failed } = await cancelRuns(runIds);
const result = await cancelTenantRuns(tenantId).orThrow();
console.log(result.requested, result.cancelled, result.failed);

// Now
const { cancelled, failed } = await cancelRuns(runIds).orThrow();
const result = await cancelTenantRuns(tenantId).orThrow();
console.log(result.cancelled.length, result.failed);
```

`CancelTenantRunsResult` and its `requested` count are gone; use
`CancelRunsResult`. On a World that does not copy its runs to the `workflows`
module, pass `mirror` so a cancelled run reads `cancelled` there.

### Approval wakes

Search for `wakeOnApproval` and `waitForApproval`.

- The event you pass to the waiter needs `createdAt`, the outbox event's own
  `createdAt`.
- Behaviour: the waiter throws `ApprovalWakeMissedError` when a request
  decided in the last 30 seconds has no hook yet. Let the error reach the
  outbox consumer so the event is delivered again; do not catch it.
- Pass `decided` to `waitForApproval`, a `"use step"` function that returns
  the decision when the request is already decided. Without it, a decision
  made before the run reached its hook is found only by the retry above.

### Starting runs

- `startOnce` rejects for a bad `key`, `lease` or `keyRetentionMs`. A
  `try` around the call without `await` no longer catches it.
- Behaviour: `startFor` with `hook` repeats a start that ended in
  `WorkflowStartError`, three times at most. Remove a retry loop of your own
  around it.

### The Supabase World

- Behaviour: the start-up checks also run on the first queued message, for a
  runtime that never calls `world.start()`. A failed check is logged as
  "The workflow World failed its start-up check" and the message stays
  queued; `world.start()` still rejects.
- `createSupabaseWorld({ pool })` throws when the pool's options name no
  connection string and no port. Set `connection: "session"` or
  `connection: "transaction"` next to `pool`.
- `better-supabase/workflow-sdk/world` no longer exports `deriveRunKey`,
  `parseKeyRing`, `parseMasterKey`, `RingKey`, `ringKeyFor`, `runCreatedAt`,
  `signDelivery`, `verifyDelivery`, `isServerless` and `resolveFlowUrl`. They
  were the World's own helpers and have no replacement. Import
  `usesTransactionPooler` from `better-supabase/postgres`.
- The tested `eve` range is `>=1.29.0 <2`. Move an older eve to 1.29.0 or
  later with `ai` 7.1.20 or later.

### Chat SDK

Search for `stateScheduler`, `scheduledAdapter`, `publishDue` and
`scheduled:`.

- The scheduler is gone with its types (`ChatScheduler`, `ScheduledAdapter`,
  `ScheduledPost`, `ScheduleInput`, `PublishDueOptions`, `PublishDueResult`,
  `StateSchedulerOptions`), and `maintain` has no `scheduled` option and no
  `posted` count. Post later with a delayed job of the queue block:

  ```ts
  await jobs.enqueue(
    "chat_reminder",
    { threadId: thread.id, text: "Did that fix it?" },
    { delay: 24 * 60 * 60, dedupeKey: `reminder:${thread.id}` },
  );

  await jobs.work("chat_reminder", async ({ threadId, text }) => {
    await bot.thread(threadId).post(text);
  });
  ```

  Inside a workflow, `await sleep("1 day")` before the step that posts does
  the same. Posts the old scheduler still holds are not moved: read "Posts
  the scheduler still holds" below before you upgrade.

- Behaviour: `chatWebhookPipeline` stores a delivery without an `externalId`
  under a hash of the adapter and the body. Keep your own `externalId` when
  the platform sends a delivery id.
- Behaviour: `deliver` skips a reply that is already `sent`, `delivered` or
  `read`, and no longer marks a reply `failed` after the platform accepted
  it. Pass `onUnrecorded` to hear about a post that could not be recorded.
- Behaviour: the inbox adapter's `stream` rethrows the source's error after
  it posts the partial text with `metadata.stream_interrupted: true`. A
  handler that relied on `thread.post(stream)` resolving after a model error
  needs a `catch`.

Nothing else in the Chat SDK entry breaks. If the app keeps its own lock so a
thread gets one answer at a time, `withThreadLease` replaces it: it waits up
to `waitMs` and throws `ThreadLeaseBusyError`. A stop button goes through
`stopOnAction` with `inboxTurnStop`, and `startForThread` with
`resumeThreadHook` of `better-supabase/workflow-sdk` keeps one run per thread
and stops it. A durable turn that answers in an inbox conversation takes
`inboxTurnStore`. Read `whatsappReplyState` where the app computed the 24-hour
WhatsApp window itself.

### Chat SDK: posts the scheduler still holds

The upgrade does not move or send the posts `stateScheduler` holds. After it,
nothing reads them: they never go out, and they stay in the chat state under
`better-supabase:scheduled` (or your `key`, or the older `chat:scheduled`)
until you delete that key. Do one of these on 0.128, before you deploy 0.129:

1. Let them go out. Stop calling `thread.schedule()` and `scheduler.schedule()`,
   keep the cron that calls `maintain` or `publishDue` running, and upgrade
   once `scheduler.pending()` returns an empty list.
2. Re-create them as delayed queue jobs. For each post of
   `scheduler.pending()`, enqueue a job with the delay until its `postAt` and
   a `dedupeKey` from its `id`, then call `scheduler.cancel(post.id)`:

   ```ts
   for (const post of await scheduler.pending()) {
     const seconds = Math.max(
       0,
       Math.ceil((Date.parse(post.postAt) - Date.now()) / 1000),
     );

     await jobs.enqueue(
       "chat_reminder",
       {
         adapter: post.adapter,
         threadId: post.threadId,
         message: post.message,
       },
       { delay: seconds, dedupeKey: `scheduled:${post.id}` },
     );
     await scheduler.cancel(post.id);
   }
   ```

   The worker of 0.129 posts each job with
   `chat.getAdapter(adapter).postMessage(threadId, message)`.

   Stop the cron that calls `maintain` or `publishDue` before you run this,
   so the scheduler does not send a post whose job is already queued. The
   loop is safe to run again: the queue keeps one waiting job per
   `dedupeKey`.

### AI SDK: gateway options

Search for `governedGatewayOptions`, `downgradedGatewayOptions`,
`byokOptions`, `tenantGatewayOptions` and `gatewayOptions(`.

| Before                                                     | Now                                                                                                               |
| ---------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `gatewayOptions(context, extra)`                           | `gatewayOptions({ context, options: extra })`                                                                     |
| `governedGatewayOptions(context, policy, extra, decision)` | `gatewayOptions({ context, policy, options: extra, downgrade: decision.downgrade })`                              |
| `downgradedGatewayOptions(gateway, downgrade)`             | `gatewayOptions({ options: gateway, downgrade }).gateway`                                                         |
| `byokOptions(keys)`                                        | `gatewayOptions({ keys }).gateway`                                                                                |
| `tenantGatewayOptions(providers, context, extra)`          | `gatewayOptions({ context, options: extra, keys })` with `keys` from `providers.keys.resolve({ organizationId })` |

`gatewayOptions` returns `{ gateway }`, and a `Result` of it only when you
pass `policy`. Behaviour: a `user` inside `options` is dropped, so merge the
options a `createAssistant` `run` receives by spreading them, as in
`{ gateway: { ...providerOptions.gateway, ...gatewayOptions({ keys }).gateway } }`.

### AI SDK: usage and cost

Search for `gatewayCost`, `gatewayRunRelease` and `costUsage`.

| Before                             | Now                           |
| ---------------------------------- | ----------------------------- |
| `gatewayCostOf(result)`            | `usageOf(result)`             |
| `gatewayCostEntries(cost, meters)` | `usageEntries(usage, meters)` |
| `gatewayRunRelease(status, cost)`  | `runRelease(status, usage)`   |
| `gatewayCostBackfill(options)`     | `costBackfill(options)`       |
| `GatewayCost`                      | `AiUsage`                     |
| `GatewayCostMeters`                | `AiUsageMeters`               |

`costUsage` is gone: `runRelease` builds the run's `usage` object.
Behaviour: `usageEntries` records the cost on `ai.cost` and `ai.market_cost`
when `meters` names no money meter. If the app recorded the cost on a meter
of its own next to `usageEntries`, remove one of the two.

The cost of a run is the sum of all its steps:

- `usageOf` reads `{ usage, steps }`. Replace `finalStep`, `totalUsage` and
  `providerMetadata` with `usage` and `steps` of the awaited `streamText` or
  `generateText` result. The results `createAssistant` and the generation
  routes pass to your callbacks carry `steps` in place of `finalStep`.
- Behaviour: `usageEntries` also writes the cache read, cache write and
  reasoning token meters. Declare them, or name your own in `meters`.
- The payload of a `costBackfill` job is
  `{ generationIds, runId, organizationId }` instead of
  `{ generationId, organizationId }`, and `onGiveUp` gets a list of ids. A job
  that is still queued with the old payload fails on 0.129, so let the queue
  run empty before you deploy.
- Behaviour: a cached answer of `cacheMiddleware` reports no usage, cost or
  generation id.

### AI SDK: assistant and policies

Search for `.prepare(` and `mergeGatewayPolicies`.

- `prepare` claims the chat before it stores the user message, and returns
  `streamId`, `runId`, `messageId` and `displaced` (the run it took over, if
  any). A caller of `prepare` holds the claim: write the answer under
  `streamId`, or end it with `runs.release`.
- `mergeGatewayPolicies` returns an error when both policies pin a region and
  the regions differ. It used to keep the app's region.
- Behaviour: a flagged message whose moderation record can't be written stops
  the turn.

### AI SDK: instructions, memory and compaction

Search for `withMemory(` and `compact:`.

```ts
// Before
instructions: await withMemory(INSTRUCTIONS, memory, organizationId),

// Now
instructions: [
  { role: "system", content: INSTRUCTIONS },
  ...(await withMemory(memory, organizationId)),
],
```

- Behaviour: `createAgentRuntime` sends the app's `instructions` and the
  agent's own as two system messages. A test that reads the joined string
  needs both.
- `compact` on `createAgentRuntime` needs `afterInputTokens`. Behaviour: the
  messages are pruned once when a model call's input reaches it, not on every
  step. Set it to the input size at which pruning pays for the cache it ends.

### AI SDK: durable turns

Search for `DurableStep`, `durableSteps`, `saveMessagesStep` and
`args.toolOrder`.

| Before                                        | Now                                    |
| --------------------------------------------- | -------------------------------------- |
| `DurableStepName`                             | `TurnStepName`                         |
| `DurableStepInput<K>`                         | `TurnStepInput<K, AiMessage>`          |
| `DurableStepOutput<K>`                        | `TurnStepOutput<K>`                    |
| `durableSteps(chats)`                         | `aiChatTurnStore(chats)`               |
| `saveMessagesStep(chats, input)`              | `runDurableStep(chats, "save", input)` |
| step `approvals`                              | step `requestApprovals`                |
| step `expire`                                 | step `expireApprovals`                 |
| `chatId` in a step's input                    | `threadId`                             |
| `DurableHook`, `DurableStop`, `DurableResume` | `TurnHook`, `TurnStop`, `TurnResume`   |
| `DurableTurnAgentResult`                      | `TurnPassResult<DurableTurnStep>`      |

- `durableTurn` needs `sleep` next to `createHook`, the Workflow SDK's
  `sleep`. An approval wait ends after seven days (`approvalTimeoutMs`), and
  what is still pending is denied.
- `createWorkflowAgentRuntime` needs `check`. Move `authorizer`,
  `authorizeTool`, `authorizeModel`, `chats` and the other check options into a
  step of your own:

  ```ts
  async function checkAgent(check: WorkflowAgentCheck) {
    "use step";

    return await workflowAgentCheck({ authorizer, chats, context }, check);
  }
  ```

- `generateId` on `durableChat` is gone; the claim creates the ids.

A step function that passes `name` and `input` on to `runDurableStep` only
needs the new types. The methods of `aiChatTurnStore` return a `Result`;
`runDurableStep` maps a failure to a Workflow SDK step error as before.
Behaviour:

- The turn's first step is `claim`. A turn that does not hold the chat ends
  with `owned: false` and writes nothing, and `durableChat` no longer calls
  `runs.attach`.
- Each pass releases its run with the cost of that pass. A report that took
  the cost of a turn from its last run has to add the runs of the message up.
- `durableChat.resume` sends the `x-workflow-stream-tail-index` header only
  when the World's stream answered; the stream store fallback has none.

## knowledge-search-gaps

For apps that use the `knowledge` block, `searchTool` of
`better-supabase/ai-sdk/embeddings`, `createAgentRuntime` with `knowledge`,
or `supabaseMemory` of `better-supabase/eve` with `knowledge`. The type
checker finds every change below except the ones marked "behaviour".

The `knowledge` SQL module moves to version 11, `memory` to 8 and `audit` to
18, so run `better-supabase upgrade`, then generate and apply a migration.
On the block's own tables the knowledge step adds `audience` to
`knowledge_collections` and `context` and `language` to `knowledge_chunks`,
and drops and rebuilds the generated `tsv` column and its index. The rebuild
rewrites the chunks table under a lock, so apply it in a quiet hour on a
large table. Deploy the migration and the new release together: the old
release calls the dropped function signatures.

On a `knowledge_collections` table the app owns, add the column in your own
migration first. The search filters on it, so it cannot be mapped away:

```sql
alter table public.knowledge_collections
  add column audience text not null default 'internal'
  check (audience ~ '^[a-z0-9][a-z0-9_-]{0,49}$');
```

On a `knowledge_chunks` table the app owns, add `context text` and
`language text not null default '<textSearch>'` and build your `tsv` from
both, or map the two columns away and keep one language:

```ts
blocks: [
  {
    block: "knowledge",
    columns: { chunks: { context: null, language: null } },
  },
],
```

### The audience of a search

Search for `knowledge.search(`, `.knowledge.search(`, `searchTool(`,
`knowledge:` inside `createAgentRuntime` and `supabaseMemory(`.

```ts
// Before
await knowledge.search({ organizationId, query });
searchTool(knowledge, organizationId);
createAgentRuntime({ knowledge: { knowledge, organizationId } });
supabaseMemory({ memory, knowledge });

// Now
await knowledge.search({ organizationId, audience: "internal", query });
searchTool(knowledge, organizationId, { audience: "internal" });
createAgentRuntime({
  knowledge: { knowledge, organizationId, options: { audience: "internal" } },
});
supabaseMemory({ memory, knowledge, knowledgeAudience: "internal" });
```

Existing collections become `internal`, and a document outside every
collection counts as `internal`, so `audience: "internal"` returns what the
search returned before. Do not add it blindly to a search that answers
someone outside the organization, such as a customer portal or a public
assistant: give the collections those answers may quote their own audience
and name that one.

```ts
await knowledge.collections
  .update({ collectionId, patch: { audience: "customer" } })
  .orThrow();

await knowledge.search({ organizationId, audience: "customer", query });
```

Decide the audience in server code, never from a value the browser sends.
A search without one fails with `invalid_input` and the hint
`KNOWLEDGE_AUDIENCE_REQUIRED`.

### SQL callers

Search your SQL, RPC calls and tests for `knowledge_search(` and
`create_knowledge_collection(`.

| Before                                                     | Now                                                 |
| ---------------------------------------------------------- | --------------------------------------------------- |
| `knowledge_search(tenant, embedding, text, ...)`           | the same call with `audiences => '{internal}'`      |
| `create_knowledge_collection(tenant, name, ..., priority)` | the same call; `audience => 'customer'` is optional |

`knowledge_search` also takes `min_similarity`, `neighbours` and
`text_weight`. A function of your own that wraps the old signature has to
pass `audiences`.

### Text matching (behaviour)

- The text half of a search matches a chunk that holds any term of the
  question, ranked by how many terms it holds and how close they stand. It
  used to need every term. A text only search therefore returns more hits;
  lower `k` or read fewer of them if you showed all.
- Next to a query embedding, a text match counts only when the chunk holds
  at least half of the terms.
- Quotes, `-` and `or` in a question are words now, not query syntax.
- The text a chunk is embedded from is its `context` and its `content`. A
  chunk without a context keeps its embedding.

### New hit fields

`KnowledgeHit` has `context`, `language`, `source`, `collectionId` and
`similarity`, all `undefined` when they do not apply. A test that compares a
hit with `toEqual` needs them; `toMatchObject` does not.

### Memory and audit

- `memory.archival.search` takes a list of namespaces in `ns`. A single
  namespace works as before.
- Behaviour: audit entries no longer hold `vector`, `halfvec`, `sparsevec`
  and `tsvector` columns, and an update of only such columns leaves no
  entry. Remove them from your `ignore` lists if you like; keeping them does
  no harm. A report that read an embedding from `old_record` or
  `new_record` has to read the table instead.
