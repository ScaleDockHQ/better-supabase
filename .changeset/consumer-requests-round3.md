---
"better-supabase": minor
---

Breaking: a user bearer token whose session this process already ended, through sign-out, a role change or account deletion, is now refused on every request, also when `verifyBearerSession` is off. Before, only the cookie path and `verifyBearerSession` caught it. An app that relied on such a token working until it expired now gets a 401 for it.

`better-supabase gen` now reads `@bsb block-table` and `@bsb column` mapping tags from the app schema files, and applies the authorization provider's `actionKeys` when it writes the permission catalog and block names. Generated output changes for apps that use either. Doctor rules BS315 and BS330 skip tables a block runs over through a mapping tag.

`--no-seed` on `db reset` and `db template save`, `--no-strict-coverage` on `db diff`, and `--no-cache` on the SQL render commands now take effect. citty passed each as the positive flag set to false, and the commands read only the `no-` name, so the flags did nothing.

Doctor rule BS428 now reads permission literals wrapped in parentheses or with chained casts, as Postgres stores them in `pg_policies`.

`better-supabase/mcp` exports `resourceMetadata`, which answers the OAuth protected resource metadata request for MCP servers that `createMcp` does not build. It uses `@supabase/server` and adds `scopes_supported` and `resource_documentation` until supabase/server#214 ships.

The data lifecycle purger lists storage objects with list v2 when the bucket client has it, which pages with a cursor instead of an offset.

Every config snippet in the docs, the skills and the README uses the list form of `blocks`, and a test keeps it that way. The client docs say that the PostgREST 401 retry is safe for writes and RPC calls.
