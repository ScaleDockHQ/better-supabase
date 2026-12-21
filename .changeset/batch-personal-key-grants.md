---
"better-supabase": patch
---

With an authorization provider, `create_api_key` now looks up direct grants once per exact scope when a signed-in user creates a personal key across tenants. It still checks each membership for permissions held through shares or row conditions when no direct grant applies. Run `better-supabase upgrade` and migrate the generated function to use the change.
