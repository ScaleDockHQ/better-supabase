---
"better-supabase": minor
---

`createWebhookInbox({ onDead })` calls a hook with `{ message, error }` once when a message is marked dead, so an app can react to the last failed attempt without counting attempts in its handler.
