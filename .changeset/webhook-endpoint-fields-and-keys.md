---
"better-supabase": minor
---

Webhook endpoints can keep the record tables they listen to and take their creator from the service role, and their writes can check separate keys.

- `blocks.webhooks.options.endpointFields: ["recordTables"]` adds `record_tables text[]` with a GIN index for the app's own row triggers. `createEndpoint`, `updateEndpoint` and the returned endpoint carry it as `recordTables`.
- `endpointFields: ["createdBy"]` lets the service role pass `createdBy` to `createEndpoint`. A user's call still records the user, and a user who names someone else gets `WEBHOOK_ENDPOINT_INVALID`.
- `create_webhook_endpoint`, `update_webhook_endpoint` and `delete_webhook_endpoint` check `permissions.create`, `permissions.update` and `permissions.delete`, or the provider's `actionKeys` for them, and fall back to the manage key, so an existing config renders the same SQL.

Run `better-supabase upgrade` after turning on `endpointFields`.
