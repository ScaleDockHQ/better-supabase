---
"better-supabase": minor
---

`useAction`, `useOptimisticAction` and `useActionForm` take `idempotent: true` and then send a new `$idempotencyKey` with each run or submit, so an action with `idempotent` runs its body once for a submit that Next.js `useOffline` replays. `useAction` in the Vue, Svelte and Solid bindings takes the same option. Without the option nothing changes.
