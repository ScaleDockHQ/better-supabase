---
"better-supabase": patch
---

Cancelling an organization deletion now lifts only the disable its own request wrote. The request keeps that value in the new `organization_deletions.disabled_at` column (`blocks.data-lifecycle` `deletions.disabledAt`), and the cancel clears the tenant only while it still holds it, so a suspension written during the grace period stays. An app's own deletions table keeps the old behaviour until it maps `disabledAt`. A suspension must write its own timestamp, not keep the one the request wrote.
