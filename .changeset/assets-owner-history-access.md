---
"better-supabase": minor
---

The assets block keeps the owner's name on each ownership period with `options.owner.name`, records past periods with `recordOwnershipPeriod`, refuses overlapping periods (`ASSETS_OWNERSHIP_OVERLAP`), and lets an owner such as a portal customer read and rename its own assets with `options.ownerAccess`. Run `better-supabase upgrade` to move the block to version 3.
