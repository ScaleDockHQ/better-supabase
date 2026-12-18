---
"better-supabase": minor
---

Run harness chats on `@ai-sdk/harness` 2 as durable `HarnessAgent` sessions,
with the Supabase World as the agent's World.

**Breaking.** `harnessRoute` needs a durable agent (`id` and a `world`, such
as `createSupabaseWorld()`) with a `HarnessV2` adapter, and the
`@ai-sdk/harness` peer is now `>=2.0.2 <3`. Sessions stored by the 1.x route
do not resume; the next turn starts a new session.

| Before                                                        | After                                                                                    |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `harnessRoute({ sandbox, cipher, steerPollMs, ... })`         | `harnessRoute({ sandboxId, ... })`                                                       |
| `route.respond`                                               | `route.respond`, plus `route.reconnect` (`useChat({ resume: true })`) and `route.cancel` |
| `steerRoute({ steering, authorize })`                         | `route.steer`, which calls `agent.steer`                                                 |
| `SteeringMailbox` (`push`, `pending`)                         | `SteeringLog` (`record`)                                                                 |
| `harnessStateCipher`, `HarnessStateCipher`, `HarnessStateKey` | removed: the World encrypts sessions                                                     |
| `HarnessRouteSession` (`detach`, `experimental_steerTurn`)    | `HarnessRouteSession` (`sessionId`, `sandboxId`, `runId`)                                |

- The session row keeps the session's ids in `resume_state`; steering reaches
  the running turn at once, from any instance, instead of a one-second poll.
- `vercelSandboxes()` adds `getSandboxSession`, the agent's resolver for
  background drives, and its `sandboxes` option needs `forChat`.
- `createWorkflowAgentRuntime` checks the model it built when a step's model is
  a `@ai-sdk/workflow` model factory.
