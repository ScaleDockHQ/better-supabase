---
"better-supabase": minor
---

Four additions for apps that keep their own tables, MCP server and workflows.

- `blocks.field-encryption.options.sealed` entries take `reveal`, which writes `public.<table>_reveal(owner, keys)` to decrypt the sealed columns by a key column (`by`, default `id`). Only the service role may call it, unless `guard` names your function `(owner, key) returns boolean` that allows a signed-in caller row by row. No policy is written. An entry without `reveal` renders the same SQL as before.
- `registerExplainPermission(server, options)` from `better-supabase/mcp/sdk` registers the `explain_permission` tool on an MCP SDK `McpServer` (`@modelcontextprotocol/server`), with the options `explainPermissionTool` takes plus `caller(ctx)`. `explainPermissionHandler` and `explainPermissionInputSchema` are its callback and Standard Schema.
- `startOnce` with a `registry` no longer starts a second run when the engine start takes longer than the lease: it renews the lease while the start runs (`lease`, default 60 seconds), and a start that takes over a key whose starter died first looks the key up in the World. The `workflows` module adds `renew_workflow_run_dispatch` and the client `runs.renewDispatch`; run `better-supabase upgrade` to get the function. A registry object without `renewDispatch` keeps the old behavior.
- `better-supabase/workflow-sdk/workflow` exports `approvalWaiter` with `create` and `wait` for use inside `"use workflow"` functions. It imports only `workflow`, so `next build` no longer fails with `node-js-module-in-workflow` when a workflow waits on an approval. `better-supabase/workflow-sdk` keeps `approvalWaiter` with `wake`, and `wakeOnApproval`, for server code.
