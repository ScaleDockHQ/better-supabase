---
"better-supabase": minor
---

MCP tool calls that need an approval use the protocol's own flow, and the official SDK adapter decides every tool call.

`approval: { elicitation: { url, secret } }` on `createMcp` and `createMcpAuth` answers a held `tools/call` from an MCP 2026-07-28 client with a URL elicitation to your approval page and a signed `requestState`. The state is bound to the approval, the tool, its arguments, the caller, their tenant and actor, the server and an expiry, and a changed or replayed one is refused. `ttlSeconds` sets the lifetime and `seen` makes each state single use. Other clients keep the `APPROVAL_REQUIRED` tool error. `_meta.approval` still resumes a call in this release and is removed in the next.

The `authorizer` of `createMcpAuth` now decides every tool. `createMcpAuth` also takes `allowedHosts`, `approval`, `operations`, `onDecision` and `exposeErrors`, and answers a foreign Origin or Host with a JSON-RPC error.

**Breaking.** These calls behave differently after the upgrade:

| Before                                                                                   | After                                                                                                                                                  |
| ---------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `registerTool(name, { description }, cb)` on a `withBetterSupabaseMcp` server            | Add `permission: "<key>"` and an `authorizer` on `createMcpAuth`, or `permission: null` for a tool every caller may run. A tool without the key throws |
| `withBetterSupabaseMcp(protect(server), auth)` around an authorization library's wrapper | `withBetterSupabaseMcp(protect(server), auth, { permissions: "server" })`                                                                              |
| An agent token (`act.kind: "agent"`) calls any tool of `createMcp` or the SDK adapter    | It calls and lists only the tools in `act.tools`; any other answers `AGENT_TOOL_NOT_DELEGATED`                                                         |
| A foreign `Origin` on `auth.serve` answers plain text                                    | The same 403 with a JSON-RPC error body                                                                                                                |
