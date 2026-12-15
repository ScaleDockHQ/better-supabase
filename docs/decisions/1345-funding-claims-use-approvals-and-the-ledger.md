# 1345: Funding claims wait for an approval and post accepted lines to the ledger

- Status: accepted
- Date: 2026-12-10
- Summary: Funding claims wait for an approval before they are sent, and accepted claim lines post to the ledger per award

## Context

The funding block records awards, care delivered against them and claims to a
funder, but a claim went from `draft` to `sent` with one call and booked
nothing on the ledger. Care declarations are rejected by the funder when codes
do not match, so an internal check before sending is the norm, and an award has
no balance a finance user can read. The roadmap named both gaps (P2, item 5).

## Decision

When the approvals block is installed with its tables, the claims table gets an
optional `approval_id` column and the module adds `request_funding_claim_approval`.
It files a request for subject type `funding_claim`, action `send`, with a
default policy of one step for holders of `funding.approve`.
`mark_funding_claim_sent` raises `FUNDING_CLAIM_APPROVAL_REQUIRED` (55000)
unless the request is `approved`. The client's `send` reads the claim's
`approvalRequired` and `approvalStatus` first, so the channel is never called
for a claim the database would refuse. Approving the request changes no claim
column; the status is read where it is used.

When the ledger block is installed, `record_funding_claim_response` posts the
accepted lines once, keyed `funding_claim:<id>:accepted`, as a
`funding.claim_accepted` transaction: one account `funding:award:<id>` per
award is debited, and `funding:billed:<currency>` is credited. Amounts are the
claim's minor units, with scale 2.

Without either block nothing changes.

## Alternatives considered

- Gate on a block option. The blocks that already use approvals (care plans,
  inventory) switch on the installed block, so funding does the same.
- Post at `send`. The funder can still reject the lines, so only accepted
  lines are posted and a rejected claim posts nothing.
- Post awards of units to the ledger. Usage per period is already computed from
  deliveries; a second record would need a period close. It stays open.

## Consequences

An app that installs approvals now has to request and approve a claim before it
sends, which is a behavior change for such apps (a changeset says so). The
claims table gains a column, and the module's generated files, catalog and
hint codes change. Delivery registration still uses its own status. Currencies
whose minor unit is not 2 digits post with scale 2, which is a limit until the
ledger takes a per-account scale from the currency.
