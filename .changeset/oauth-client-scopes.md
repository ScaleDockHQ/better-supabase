---
"better-supabase": minor
---

The access functions now honour only the OAuth scopes a client may use. `authorization.delegation.clients` (from the provider) and `blocks.permissions.clients` map a `client_id` to its scopes, or to `true` for all of them, with `'*'` for clients the map doesn't name. Without an entry, a client may use only the scopes `scopes` maps, so a raw per-permission scope such as `platform:user:manage` no longer grants that permission to any OAuth client. When no scopes are mapped, every scope still counts. Tokens without a `client_id` are not filtered. `better_supabase.client_may_use(client, scope)` answers the check in SQL.
