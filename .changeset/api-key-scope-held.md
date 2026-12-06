---
"better-supabase": minor
---

Breaking: an API key carries only scopes its creator holds. `create_api_key` and `rotate_api_key` (the api-keys block, version 5) refuse a scope the caller does not hold in the key's tenant with `API_KEY_SCOPE_NOT_HELD` (SQLSTATE `42501`), for a signed-in user as well as for a token. Before, only a caller whose token came from an API key, an OAuth client or an agent was limited, so a member with only `api_keys.manage` could create a tenant key with `members.update_role`, which a server route that trusts tenant-key scopes (`serviceRoles`, a provider claim) would honor.

- A scope must be a permission key the caller holds, checked with `can()`. A name that is no permission key, such as `deals:read`, is held by nobody: only the service role can give a key one.
- `*` and `prefix.*` need every permission key they stand for, the interactive-only ones aside. A caller who lacks one gets the error; the key is never narrowed. Under the provider access model without a permission catalog, a pattern is refused.
- A personal key without a tenant needs each scope in every tenant of its user.
- Rotating copies the old key's scopes, so the caller who rotates must hold them too.
- The service role is not checked. A server route that creates keys from the service role for a caller checks that caller's permissions first.

Run `better-supabase upgrade`, generate a migration and run `better-supabase add --adopt`. A route or form that creates keys with free-form scopes moves to permission keys the user holds, or to the service role.

Stored keys keep their scopes: the upgrade can't tell which keys are still meant to have them, since a creator's permissions today can differ from when the key was made. The api-keys docs page, under "Keys created before this check", has the query that lists active tenant keys with a scope their creator (or, for a personal key, its user) does not hold. Revoke each key it lists, or rotate it from the service role with the scopes it should have.
