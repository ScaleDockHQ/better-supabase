---
"better-supabase": minor
---

The leave block has a team calendar that needs less than `leave.read`. `calendar({ organizationId, from, to })` and `leave_calendar(tenant, starts, ends)` return `{ entries, truncated }`: the approved leave in a range of up to 400 days with who and when, at most 2,000 requests with `truncated` set past that, but no notes, amounts, balances, pending or rejected requests, and no type for a type in `options.feed.hideTypes` or another member's confidential type. Holders of `leave.read` can call it, and `permissions.calendar` names a key that opens only the calendar, so members can see who is away without reading each other's requests. Without that key nothing changes.
