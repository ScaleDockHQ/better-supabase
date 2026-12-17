---
"better-supabase": minor
---

The assets block takes `options.lifecycle`, the status moves each asset may make, and checks them through the state-machine block, which it then installs: a move outside the lifecycle fails with `STATE_TRANSITION_INVALID` and each move is kept in the status history. `initial` sets the status a new asset starts in. The assets page also explains why `gen` refuses an assets key granted to a portal role on its own assets, and how staff keys with `ownerAccess` replace it.
