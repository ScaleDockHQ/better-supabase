---
"better-supabase": minor
---

An authorizer now sees what an agent was delegated. For an agent, `context.actor` of an authorization request carries `tools`, the names it may call, and `readOnly`, next to `kind` and `id`. They come from the token's `act` claim, or from the run of `createAgentRuntime`. Without `tools` in the claim the agent may call none, and without `read_only` it is read-only.

An in-app run is read-only unless you pass `write: true`. An authorizer that reads `readOnly` may refuse a run's write tools until you do.
