---
"better-supabase": minor
---

The data-lifecycle block reads the pending deletions of up to 1000 organizations in one call with `organizationDeletions(organizationIds)`, backed by the new `organization_deletions_of(tenants)` function, so a list of the caller's organizations needs one round trip instead of one per organization.
