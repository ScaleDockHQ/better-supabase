# 1375: Campaigns send to a segment with consent and suppression checked at send time

- Status: accepted
- Date: 2026-12-11
- Summary: Campaigns send to a segment with consent and suppression checked when a recipient is claimed, not at launch

## Context

BS-N6 asks for campaign audiences, consent and suppression with attribution.
`segments` already holds a materialized filter over a subject type, `consents`
answers whether a record has consented to a purpose, and `notifications` keeps a
global address suppression list with one-click unsubscribe tokens. `sequences`
sends multi-step outreach one enrollment at a time. What is missing is one
message to a whole audience, a suppression list that belongs to the
organization, a throttle, and a way to tell which campaign led to an order.

## Decision

- A `campaigns` block, category `crm`, with four tables: `campaigns`,
  `campaign_recipients`, `campaign_suppressions` and `campaign_conversions`.
  The audience is a segment, not a saved view: a segment is the block that
  stores members and fires `segment.entered`, and a view is a UI filter.
- `launch_campaign` refreshes the segment and copies its members into
  recipients. The addresses come from the `addresses` option, which maps each
  subject type to the columns of its table, because the block cannot know how an
  app names them. The SQL is rendered per subject type, as `segments` does.
- Consent and suppression are checked in `claim_campaign_batch`, when a
  recipient is claimed, so a withdrawal or an unsubscribe between launch and
  send holds the message back. The check reads the organization's suppression
  list for the campaign's channel and for `*`, and calls `consent_missing` when
  the campaign names a `consentPurpose` and `consents` is installed. A held back
  recipient is `skipped` with a reason and an event. The block does not add
  consent purposes of its own; an app creates `marketing_email` or any other
  purpose in `consents`.
- The throttle is `throttle_per_minute`, counted from the recipients claimed in
  the last minute, so every runner shares one budget and a crashed run does not
  lose it. Claims use `for update skip locked`.
- Delivery goes through a `CampaignSender` passed to `createCampaigns`, not
  through `BlockPorts`, because the mail port is bound to a mail-sync account
  and the block also sends SMS and WhatsApp. The runner, `dispatch()`, is a
  manifest schedule that runs every minute with the service role. Rendering uses
  `renderMergeFields`, the unsubscribe header uses `unsubscribeTarget` and
  `mailHeaders`, and `unsubscribe(scope)` plugs into
  `createUnsubscribeHandler` as its `apply`.
- Suppressions are per organization, separate from the global notifications
  list, because an unsubscribe from one company's newsletter must not silence
  another's. A bounce or an unsubscribe suppresses the campaign's channel and a
  complaint suppresses every channel. `suppress(input)` matches the
  `SuppressionWriter` that `resendWebhook` writes through, by the message id.
- Attribution is last touch: `record_campaign_conversion` credits the record's
  most recent sent recipient inside a window (30 days by default) and is
  idempotent on a reference.

## Alternatives considered

Adding campaigns to `sequences` would make a one-off blast an enrollment per
recipient with steps it does not need. Using the notifications suppression table
would couple an organization's list to every other organization. Checking
suppression only at launch is simpler and sends to someone who unsubscribed an
hour ago. Multi-touch attribution needs a weighting rule that apps disagree on;
the conversion row keeps the recipient, so an app can compute its own.

## Consequences

A launch writes one row per member, so the segment's `maxMembers` option
(10,000 by default) bounds a campaign. Open and click tracking is only what the
provider reports through `recordFeedback`; the block hosts no tracking pixel.
