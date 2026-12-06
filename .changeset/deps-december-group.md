---
"better-supabase": patch
---

`harnessRoute` takes a `sandbox(context, chatId)` option, because `@ai-sdk/harness` 1.0.200 removed the agent-level sandbox and its `createSession` now requires a `sandboxSession`. Return a sandbox session, such as `vercel.forChat(...)`'s, or a `HarnessAgentSandboxCreator`. The `@ai-sdk/harness` peer range is now `>=1.0.202 <2`.

`better-supabase/orpc` needs oRPC 2.0.0-beta.54, which renames `COMMON_ERROR_STATUS_MAP` to `COMMON_ERROR_STATUSES`; the `@orpc/server` peer range is now `>=2.0.0-beta.54 <3`. The CLI reads TypeScript with `oxc-parser` 0.161.0.
