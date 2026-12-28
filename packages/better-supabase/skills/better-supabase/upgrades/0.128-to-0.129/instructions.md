---
from: "0.128"
to: "0.129"
breaking:
  workflow-and-chat-sdk-runtime: "Run keys belong to a tenant, cancelling runs returns one result shape, and the chat scheduler is gone."
codemods: []
---

# 0.128 to 0.129

## workflow-and-chat-sdk-runtime

For apps that import `better-supabase/workflow-sdk`,
`better-supabase/workflow-sdk/world` or `better-supabase/chat-sdk`. The type
checker finds every change below except the ones marked "behaviour".

The `workflow-sdk` SQL module moves to version 12, so run
`better-supabase upgrade`, then generate and apply a migration. The step adds
`tenant_id` to `workflow.workflow_run_keys`, fills it from each key's run and
drops the run key functions without a tenant. Deploy the migration and the new
release together: the old release calls the dropped functions.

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
  the same. Posts the old scheduler still holds in the chat state are not
  moved: publish them before you upgrade, or enqueue them again.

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
