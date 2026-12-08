---
"better-supabase": patch
---

Doctor's BS213 counts a tenant column as pinned when every write policy checks it against one of the authorization provider's `permissionFilters`, such as `organization_id = any(array(select <schema>.permitted_organization_ids('<key>')))` or the `in (select ...)` form, named as the provider declares it. BS346 no longer reports the share-links subjects that installed blocks contribute (`calendar`, `calendar_user`, `leave_feed`, `leave_team_feed` and others) as unknown record types: it reads them from the block, as its SQL does.
