---
"better-supabase": minor
---

Consolidate extension contracts, tighten security and precision defaults, and add operational controls:

- Breaking: `PaymentProvider` now uses `apiVersion: 3` with unversioned payment inputs. `@better-supabase/mollie` rejects unsupported fees and mandates before dispatch instead of ignoring them.
- Breaking: `Embedder` now uses `apiVersion: 2` across `knowledge`, `memory`, and `search`. Retired the deprecated `tasks.remove`, `deals.remove`, `remove_initiative`, `delete_task`, `delete_deal`, and `*.deleted` aliases.
- Breaking: `membershipsExtension` defaults `onMissing` to `"error"`, `createAgentRuntime` fails closed when tools have no authorizer or explicit public permission, `gen.codecs.int8` and `gen.codecs.numeric` default to `"string"`, and `comments.page` uses `sentAt` cursors with accurate `hasMore` reporting at the 500-row cap.
- Add `authorization.doctor.cwd`, `queue.drainAll`, `DownloadOptions.maxBytes`, pre-dispatch signed URL `ttl` validation, and a Realtime private replay cap of up to 100 messages.
