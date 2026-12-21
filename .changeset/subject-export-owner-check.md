---
"better-supabase": patch
---

`request_subject_export` no longer exports a record to every holder of the export permission. A record type that declares an `export` action, such as `permissions: { export: { owner: "owner_user_id" } }` on a personal AI chat thread, is exported only to callers that action lets in. A type that declares `read` also needs the caller to read the record, and a messaging conversation or message needs the caller to read its conversation, so a private conversation reaches only its members. The record's own row now leaves out the columns the table's exports omit and every credential-like column (`token`, `secret`, `_hash`, `password`, `api_key`, `license_key`), such as a share link token.

To migrate, declare `permissions.export` on each record type that belongs to one person (its owner column, or a `check` function that also lets participants in), then run `better-supabase upgrade` and generate the migration.
