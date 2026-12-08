---
"better-supabase": minor
---

Realtime topics skip joins the token shows will be refused, `fanOut` can send in paced batches from the database, and presence states have a byte cap.

- A private topic with a `permission` no longer joins when the Realtime token's `permissions` claim lists the caller's keys in the topic's tenant and none covers the key. `onStatus("error")` runs and `ready` rejects with a `DbException` of kind `forbidden` and hint `REALTIME_JOIN_FORBIDDEN`, as for a join the server refuses. Breaking for apps whose authorization provider grants the key on single instances to callers who lack it in the tenant: set `permission: { key, guard: false }` on those topics to join as before.
- The realtime-tables module adds `better_supabase.broadcast_many(messages jsonb)`, callable by the service role only. Run `better-supabase upgrade` and generate a migration to get it. `topic.fanOut` uses it when you pass `transport` (`sqlTransport(postgres.asService())`), at 40 messages a second by default (`batch: { size, pauseMs }`), which keeps a fan-out under the Free plan's 100 messages per second.
- `track` refuses a presence state whose JSON is larger than the topic's `presenceMaxBytes` (default 256,000 bytes, the smallest presence payload a Supabase plan accepts) with a `validation` error and the hint `REALTIME_PRESENCE_TOO_LARGE`.
