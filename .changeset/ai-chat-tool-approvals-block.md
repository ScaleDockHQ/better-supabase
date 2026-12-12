---
"better-supabase": minor
---

The `ai-chat` block's `approvals: "block"` option files each waiting tool call as a request on the `approvals` block, under the tenant's approval rules for the tool, and `approvals.setPolicy` with `ask` adds such a rule. `approvals.consume` uses an approved call once, right before the tool runs, and refuses it when the tool input changed since the approval. The default, `approvals: "table"`, keeps the decision on `ai_tool_approvals`. Run `better-supabase upgrade` and generate a migration: `ai-chat@8` adds `request_id` and `consumed_at` to `ai_tool_approvals`.
