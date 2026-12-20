---
"better-supabase": minor
---

Messaging: the new `documentCheck` option names an app function `(document jsonb) returns boolean`. `send` and `edit` refuse a document it doesn't accept with `MESSAGING_DOCUMENT_INVALID`, so an app that reads documents with a strict schema can keep a malformed comment out instead of failing a whole list. Without it a document stays any JSON.
