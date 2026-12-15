# 1361: Stored value is lots on a ledger with a liability

- Status: accepted
- Date: 2026-12-11
- Summary: Stored value is lots on a ledger with a deferred revenue liability, spent earliest expiry first, with exact paid shares and gift card codes kept as hashes

## Context

A business that sells credits, prepaid packs (ten lessons, five hours) or gift
cards owes its customers the unused part. The `passes` block counts uses of one
benefit and the `ledger` block keeps balances, but nothing tied a sale, a
balance, an expiry and the revenue still owed together. CK-N15 and BS-N15 ask
for a stored-value ledger with balances, redemptions, expiry and liability
posting to the ledger and accounting blocks.

## Decision

- A new block `stored-value` with the SQL module of the same name. It requires
  `memberships`, `permissions`, `subjects` and `ledger`, and integrates
  `outbox`, `audit` and `accounting`.
- Three tables. A wallet is one customer's balance in one currency or unit and
  kind (`credit`, `pack`, `gift_card`), or one gift card. A lot is one issue
  of value with its expiry and what was paid for it. A movement is an
  append-only line of the history. A wallet's balance is the sum of its usable
  lots, so there is no balance column to drift.
- Spending takes lots with the earliest expiry first, in one transaction, and
  fails with `STORED_VALUE_INSUFFICIENT` before it takes anything. A request
  key makes a repeat return the first result; one request that spans several
  lots writes one movement per lot, keyed by a slice number.
- What was paid is the liability. The paid share of each removal is
  `floor(paid * removed_after / quantity) - floor(paid * removed_before /
  quantity)`, so the shares of a lot always add up to exactly what was paid, in
  minor units, with no remainder lost. A spend or an expiry releases its share
  to revenue, and a refund pays it back.
- Every movement posts on the ledger: the wallet's account against a pool
  account per unit, which cannot go negative on the wallet side. With
  `accounting` installed three sources book the sale (bank against deferred
  revenue), the release (deferred revenue against revenue, reversed in
  direction when a restore gives value back) and the refund (deferred revenue
  against bank). There is no liability role in the chart, so the existing
  `deferred_revenue` role carries it.
- A gift card keeps the SHA-256 hash of its code, without case or dashes, and
  the last four characters. The code is returned once, from the call that
  issued it, and never stored.
- Expiry is a function, `expire_stored_value`, that a cron job calls. A lot
  past its date is already excluded from the balance and from spending, so a
  late job changes the books and not what a customer can spend.

## Alternatives considered

- Reuse the `passes` credits. Rejected: a pass is a membership benefit with
  its own cycle, while stored value is sold and refundable and must split the
  money it was bought with.
- One balance per wallet with a daily decay. Rejected: it loses which lot
  was paid for, so the liability and the refund cannot be exact.
- Keep the gift card code. Rejected: a stored code is a bearer credential in a
  backup.

## Consequences

An app that sells packs installs one block and one cron job (`expire`). Free
value (a grant) has no paid share and moves no liability. Gift card transfer
between wallets and negative adjustments are not built; a correction is a
refund or a new grant. Revisit if breakage (value that never expires and is
never claimed) must be recognized on a schedule.
