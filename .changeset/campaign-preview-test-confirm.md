---
"better-supabase": minor
---

Campaigns get a confirmation step before a mass message goes out:

- `previewAudience({ campaignId, refresh, sample })` counts the records a launch would reach after consent and suppression, the ones it would hold back by reason, and returns a small sample. It writes nothing.
- `testSend({ campaignId, to, variables })` sends the rendered message to up to 5 addresses, or to the caller's own address, marked `test: true` with a `[Test]` subject. It writes no recipient, so stats, feedback and suppressions never see it. A campaign takes 20 tests an hour and an organization 100. It records `campaign.test_sent`.
- `launch` takes `confirmedCount` and fails with a `conflict` (`CAMPAIGN_AUDIENCE_CHANGED`) when the audience grew past it.
- The `launchApproval` option makes a launch wait for an approved request from the approvals block, filed with `requestLaunchApproval`. Without the approvals block it does nothing.

The new `campaign_test_sends` table and the changed `launch_campaign` signature need `better-supabase upgrade` and a migration.
