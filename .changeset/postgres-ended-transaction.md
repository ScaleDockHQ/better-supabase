---
"better-supabase": patch
---

`createPostgres()` refuses a statement sent on a transaction's client after that transaction ended. Such a statement ran on the pooled connection without the role and claims. A connection the server closes between two statements of a transaction now fails that transaction with the server's reason; before, the unhandled `error` event could stop the process.
