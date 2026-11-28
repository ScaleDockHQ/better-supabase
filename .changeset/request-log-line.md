---
"better-supabase": minor
---

`createNext()` takes `debug.log`, which writes one `bsb.request` line per request once its response is done: the database calls, waves and time, and the slowest calls with their wave. Pages whose shell comes from the CDN never send the stats header to the browser, so this is how to see their database work in the platform's logs. `debug.log: { slowMs: 200 }` logs only the slow ones.
