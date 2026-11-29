---
"better-supabase": minor
---

eve 1.6 is the peer floor (`>=1.6.0 <2`). `@vercel/sandbox` 5 is in range (`>=4.1.0 <6`, so eve's bundled 4.x still fits) and `@supabase/mcp-server-supabase` 0.21 is the catalog pin.

`sessionHistory` now returns eve's history parts by default: text, a user file and a completed tool call. Pass `include: "text"` for the previous `{ id, role, text }` shape. `capEveParts` keeps a composer at eve's 64-part limit.

`supabaseSubscriptions` relays outbox row events to eve channel subscriptions, scoped to the subscriber's tenant. The sync also stores a failed turn's full error on `usage.errorInfo` and marks a session failed when it ends with an error.

Dynamic schedules are imported from `eve/schedules`. `eve/experimental/schedules` still exports them.
