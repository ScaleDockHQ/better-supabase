---
"better-supabase": minor
---

The `profiles` block takes `privateColumns`, such as `["email"]`: `authenticated` then gets `select` on every other column only, so members can no longer read a colleague's email through the table even when a read policy lets them see the row, while `my_profile()` still returns the caller's own. `emailReadPermission` adds `profile_emails(organization)` and `profiles.memberEmails(organizationId)`, which return the emails of an organization's members to a caller who holds that permission there. Without the options nothing changes.
