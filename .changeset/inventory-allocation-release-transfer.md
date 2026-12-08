---
"better-supabase": minor
---

Releasing what is left of a partly fulfilled stock allocation now closes it as `fulfilled` with its quantity lowered to what was fulfilled, instead of `released`, so `restoreAllocation` can still put a cancelled shipment back; a transfer moves only what is left to fulfill and leaves the fulfilled part with the old document. Four new inventory options, off by default: `uncheckedAllocations` adds `release_allocation_unchecked` and `transfer_allocation_unchecked` (no permission check, service role only) for an app's own security definer functions, `releasedAllocations: "delete"` deletes released rows that fulfilled nothing, `transferBackorders: false` transfers held stock only, and `mergeTransfers` adds a transfer to the target line's open allocation. See ADR 1322.
