---
"better-supabase": minor
---

Unify AI SDK streaming pre-flush helpers (`preFlushUIChunks` and `preFlushUIChunkCount`), explicit `sendSources` visibility, durable `data-*` message saving, and AI Gateway 424 classification; switch Workflow starts to stable `hook` and `minRetention` options; add `tenantPolicyOnly` purchase invoice submission, `comments.page`, `TableTagEntry` formatters, `invalidateAll` with `refresh` forwarding, chunked `stateMachine.states` over 200 IDs, per-verb template row policies, `partialRelease: "held-only"` in `blocks.inventory`, and `$from` thenable support in `better-supabase/better-result`. Breaking: `Embedder` now requires `apiVersion: 2` (`EmbedResult`), and `snapshot` accepts snapshot v3 only.
