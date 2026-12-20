---
"better-supabase": patch
---

Expenses: with the sessions block and its `policies` on (the default), every expenses function a user calls refuses a token whose session was signed out or ended, or whose user was banned (`SESSION_REVOKED`). These functions run as their owner, so the restrictive `bsb_session_active` policy alone didn't stop such a token before it expired.
