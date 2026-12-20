---
"better-supabase": patch
---

A webhook endpoint whose owner's account is deleted is now turned off, with `disabled_reason` `owner_removed`, and its queued deliveries are dead-lettered. Before, `created_by` became null and the endpoint was treated as a service endpoint, so it received every event that declared no read permission.
