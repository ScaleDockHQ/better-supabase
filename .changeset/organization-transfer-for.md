---
"better-supabase": minor
---

The `organizations` block adds `transfer_ownership_for(organization, new_owner, reason, former_role)` and `transferOwnershipFor({ organizationId, newOwnerId, reason, formerRole })` for the service role, or platform staff with the platform key in `permissions.transferOwnershipPlatform`. It makes a member the owner and gives every other owner `former_role` in the same statement, and records the reason and the previous owners in the `organization.ownership_transferred` event. It locks the organization's memberships so concurrent calls can't leave two owners, refuses the owner role as `former_role` (`ORGANIZATION_FORMER_ROLE_OWNER`), runs `after_member_change` for each demoted owner too, and is granted to the service role alone unless `transferOwnershipPlatform` is set. Before, a service role call to `transfer_ownership` promoted the new owner but demoted nobody.
