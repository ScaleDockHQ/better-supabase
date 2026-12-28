---
"better-supabase": minor
---

Breaking: the Workflow SDK and Chat SDK integrations close eight gaps and drop the chat scheduler.

Workflow SDK (`better-supabase/workflow-sdk` and the Supabase World):

- A run key belongs to a tenant. `startOnce` in one tenant no longer returns the run another tenant started with the same key. `WorkflowRunKeys.claim`, `set` and `release` and `runForKey` take the tenant, and the `workflow-sdk` SQL module is at version 12.
- `wakeOnApproval` throws `ApprovalWakeMissedError` when a request decided in the last 30 seconds (`retryMissedForMs`) has no hook yet, so the outbox delivers the event again instead of acknowledging a wake nobody received. `ApprovalOutcomeEvent.createdAt` is required, and `waitForApproval` takes `decided` to read a decision made before its hook existed.
- `cancelRuns` and `cancelTenantRuns` share one result, `{ cancelled, settled, failed }`, return a `Result`, use the World's `cancelMany` when it has one, and take `mirror` to record the runs as `cancelled` in the `workflows` module. `CancelTenantRunsResult` is gone.
- `startFor` with a `hook` repeats a start the World could not confirm (`WorkflowStartError`) with the same token, three times at most. `startOnce` rejects for a bad option instead of throwing when called.
- The Supabase World runs its start-up checks once, on the first queued message, so they also run when nothing calls `world.start()`. With a `pool` it reads the pooler mode from the pool's options, and throws when they name no connection string and no port unless you set `connection`.

Chat SDK (`better-supabase/chat-sdk`):

- `chatWebhookPipeline` stores a delivery without an `externalId` under a hash of the adapter and the body, so a platform retry is handled once.
- `deliver` never posts a reply twice when the bookkeeping fails after the platform accepted the post. It skips a reply that is already `sent`, `delivered` or `read`, and calls `onUnrecorded` when the post could not be recorded.
- The inbox adapter's `stream` posts the text it has when the source throws, with `metadata.stream_interrupted`, then rethrows the source's error. With a stream store it used to post the partial text as a complete reply and resolve.
- `stateScheduler`, `scheduledAdapter`, their types, `maintain`'s `scheduled` option and `posted` count are gone. Post later with a delayed queue job or a workflow `sleep`.

Run `better-supabase upgrade`, then generate and apply a migration.
