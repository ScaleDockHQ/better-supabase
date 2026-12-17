---
"better-supabase": minor
---

Only people can decide a tool approval. The assistant answers 403 `ACTOR_APPROVAL_FORBIDDEN` to a decision from an API key, an OAuth client, an agent or the service role. Pass `actor: assistantActorOf(session)` in the context of your chat route to turn it on there; the AG-UI endpoint always does it.
