---
"better-supabase": minor
---

The `organizations` block adds `transfer_ownership_for(organization, new_owner, reason, former_role)` and `transferOwnershipFor({ organizationId, newOwnerId, reason, formerRole })` for the service role, or platform staff with the platform key in `permissions.transferOwnershipPlatform`. It makes a member the owner and gives every other owner `former_role` in the same statement, and records the reason and the previous owners in the `organization.ownership_transferred` event. Before, a service role call to `transfer_ownership` promoted the new owner but demoted nobody.
