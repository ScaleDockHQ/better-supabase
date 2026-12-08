---
"better-supabase": minor
---

Breaking: `createMcp` registers only `<table>_list` and `<table>_get` for a table in `resources` that sets no `operations`. For a synthetic schema of 50 tables that cuts `tools/list` from 405,851 to 153,441 bytes. To keep the write tools, name them in the table's `operations`, or set `tableOperations: "all"` to restore every operation for every table (`tableOperations` also takes a list, such as `["list", "get", "create"]`).

Breaking: every tool that returns data now has a byte budget and marks its result as untrusted data. `<table>_get`, `_create`, `_update` and custom tools are cut at `resultBudget` (32,768 bytes by default; set it on the server, on a resource or on one tool), keep the shape their `outputSchema` describes, and name each cut value after the data. A list row that alone exceeds `listBudget.maxBytes` comes back with its largest values cut and listed in `truncated.values`. Custom tool results are wrapped in `<untrusted-data-{id}>` tags like table tool results; set `untrusted: false` on a tool whose result holds no stored or third-party text. `budgetedResult` and `fitValue` are exported for tools on the official MCP SDK.

`explainPermissionTool` takes an `explain(userId, key)` function, so an authorization provider can answer from its own data in place of the permissions block.
