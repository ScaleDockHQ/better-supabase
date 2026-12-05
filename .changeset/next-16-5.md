---
"better-supabase": patch
---

`better-supabase/next` is built and tested on Next.js 16.5.0; the `next` peer range stays `>=16.4.6 <17`. On 16.5 a `"use cache: remote"` function that calls `bsb.public()` or `bsb.remote()` is keyed on the build, so its entries end with each deploy, and `bsb.durableCached()` is the way to keep a read across deploys. The Cache Components page describes the `prefetch="navigation"` link stage and what `refresh()` clears in the browser.
