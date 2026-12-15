---
"better-supabase": minor
---

**Breaking for clients that parse the header:** the `RateLimit` response field follows draft-ietf-httpapi-ratelimit-headers-12, which renamed its parameters. `RateLimit-Policy`, `Retry-After` and the options of `rateLimitHeader()` are unchanged.

| Old           | New           |
| ------------- | ------------- |
| `r=<units>`   | `a=<units>`   |
| `t=<seconds>` | `w=<seconds>` |

Several limits under one policy name are reported once, with the least left.
