---
"better-supabase": minor
---

Adds the `sync` block (ADR 1371) for pushing records to an outside system such as an accounting package. It stores connections that hold a credential reference and never the secret, id maps between local and remote records, a status per record and retries that respect rate limits, so a 429 delays one record and not the others. Asking for the same content twice pushes once. You implement the `SyncProvider` port once per system and call `run`, `pull` or `handleWebhook`. New permissions are `sync.read`, `sync.request` and `sync.manage`.
