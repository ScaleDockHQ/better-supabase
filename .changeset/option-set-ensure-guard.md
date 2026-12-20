---
"better-supabase": patch
---

Option sets: `ensure` refuses a `scopeId` for a field that isn't bound with a scope column, or one over 200 characters (`OPTION_SET_SCOPE_INVALID`), and a read-only session can read an existing default set but no longer creates one (`ACTOR_READ_ONLY`).
