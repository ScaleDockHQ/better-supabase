---
"better-supabase": minor
---

An API key can now carry a permission its creator holds only through shares or row conditions. The api-keys scope check asks the new `better_supabase.can_reach()`, which also counts the tenants an authorization provider names in the new optional `functions.idsReaching` template. Without that template, `can_reach()` answers as `can()`.
