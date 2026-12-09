---
"better-supabase": patch
---

`resumeUIStreamResponse` and the durable chat resume now send exactly the chunks from `startIndex` on, without repeating a text or reasoning start the client already has, and `onError` now receives the error the run wrote instead of its message text.
