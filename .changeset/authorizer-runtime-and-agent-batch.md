---
"better-supabase": minor
---

Extend the `Authorizer` contract (`apiVersion: 1`) with three optional, provider-neutral additions:

- `AuthorizerRuntime.sessionKey` carries `sessionCacheKey(snapshot)` for verified user sessions (unset for API keys, anonymous callers and support sessions) across server contexts, route guards, resources, MCP tools, oRPC block verbs, tenant share hooks and `accessFor`, plus `runtimeOfContext` from `better-supabase/server`.
- `AuthorizationContext.untrusted` marks AI agent tool checks that follow external content. `createAgentRuntime` accepts `authorizer`, `context` and `untrusted`, mapping `approval-required` to `user-approval` and treating a throwing `untrusted` check as untrusted.
- `agentPermittedTools` and `authorizedToolOutcome` in `better-supabase/ai-sdk/agents` evaluate an agent's tool list in one `evaluations` batch through `outcomesOfMany` so apps can hide disallowed tools before the model sees them.
