# 1410: Claim a start key with a start hook

- Status: accepted
- Date: 2026-12-15
- Summary: `startOnce` without a `registry` claims its key with an atomic start hook on Worlds that have them

## Context

ADR 0209 let `startOnce` claim a key in the run registry or in the Supabase
World's run keys, and throw otherwise. An app on the Vercel, Postgres or Local
World that doesn't install the `workflows` block could only use `startFor`,
whose lookup two racing starts both miss. Those Worlds now admit a run and its
start hook in one step, and refuse a second start with the same token.

## Decision

Without a `registry` and without run keys, `startOnce` starts the run with a
hook whose token is `bsb:once:` and the JSON list of the tenant and the key, when
the World declares `atomicStartHook`. The start that loses resolves to the run
that owns the token. The hook holds the token for `keyRetentionMs` (one hour by
default) when the World declares `hookRetention`, so a run that ends before
`world.analytics` lists it can't be started again. Later starts find the run by
its attributes. A World with neither still throws.

That lookup now filters by `bsb.tenant` too, in `startFor` as well. Two tenants
that used the same key got each other's run.

## Alternatives considered

- Use the hook with a `registry` as well. ADR 1320 rejected it: the registry
  already decides who starts, and it works on every World.
- Hold the token for as long as the World keeps runs. The retention differs per
  World and plan, and a long one keeps tokens of runs nobody looks for.
- Fall back to the lookup on a World without start hooks. It hides the race
  `startOnce` exists to remove.

## Consequences

A run started this way has a hook nothing waits on. Once the World deletes the
run, its key can start a new one; a key that has to last longer needs the
registry. The Supabase World's run keys stay global, so its callers put the
tenant in the key. Revisit this record when the World keeps keys itself.

## Amendment (1470)

The Supabase World's run keys are no longer global. `workflow_run_keys` is
keyed on the tenant and the key, and `WorkflowRunKeys` takes the tenant in
`claim`, `set` and `release`, so callers stop putting the tenant in the key.
See [1470](1470-scope-the-supabase-worlds-run-keys-to-the-tenant.md).
