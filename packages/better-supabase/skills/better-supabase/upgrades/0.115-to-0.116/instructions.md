---
from: "0.115"
to: "0.116"
breaking:
  durable-harness-route: "`harnessRoute` needs a durable agent on `@ai-sdk/harness` 2."
  connected-tools-watch: "`ConnectedTools` has a required `watch` method."
  peer-ranges: "The AI SDK, Workflow, eve and Vercel peers have new minimums."
codemods: []
---

# 0.115 to 0.116

## durable-harness-route

The agent needs an `id`, a `world` such as `createSupabaseWorld()` and a
`HarnessV2` adapter. Sessions stored by the 1.x route do not resume; the next
turn starts a new one.

| Before                                                        | After                                |
| ------------------------------------------------------------- | ------------------------------------ |
| `harnessRoute({ sandbox, cipher, steerPollMs, ... })`         | `harnessRoute({ sandboxId, ... })`   |
| `steerRoute({ steering, authorize })`                         | `route.steer`                        |
| `SteeringMailbox`                                             | `SteeringLog`                        |
| `harnessStateCipher`, `HarnessStateCipher`, `HarnessStateKey` | nothing; the World encrypts sessions |
| `HarnessRouteSession` `detach`, `experimental_steerTurn`      | `sessionId`, `sandboxId`, `runId`    |

## connected-tools-watch

Add it to an implementation or a test double you wrote yourself.

## peer-ranges

Update the ones the app has: `ai` 7.1.10, `@ai-sdk/react` 4.0.206,
`@ai-sdk/mcp` 2.0.117, `@ai-sdk/workflow` 2.0.132, `@ai-sdk/harness` 2.0.2,
`@ai-sdk/sandbox-vercel` 1.0.214, `chat` 4.49.0, `workflow` 5.13.0,
`@workflow/world` 5.5.1, `@workflow/world-postgres` 5.8.0, `eve` 1.18.0,
`@vercel/functions` 4.0.3, `@vercel/connect` 3.0.3, `@vercel/firewall` 2.0.2,
`@supabase/supabase-js` 2.120.1. Doctor BS601 lists a peer outside its range.
