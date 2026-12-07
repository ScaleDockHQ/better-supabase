---
"better-supabase": minor
---

Realtime reads the session once for many channel joins and a reconnect instead of once per channel, through a token memo that `createClient` and the first private join install (`memoizeRealtimeToken` in `better-supabase/realtime` for your own client). Presence `track` and `untrack` send at most five events per 30 seconds on a channel, so Realtime no longer closes the channel on a burst. `./realtime` and `./react` no longer import realtime-js's subscribe states as a value.
