---
"better-supabase": patch
---

`list_api_keys`, `page_api_keys`, `revoke_api_key` and `rotate_api_key` now let an OAuth client, an API key or an agent reach its user's own keys only when its scopes carry the own-keys permission (`api_keys.own`), as `create_api_key` already required. Before, any delegated token could list, revoke or rotate the user's personal keys.
