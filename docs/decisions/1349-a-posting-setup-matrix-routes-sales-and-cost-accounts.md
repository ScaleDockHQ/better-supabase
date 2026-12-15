# 1349: A posting setup matrix routes sales and cost accounts

- Status: accepted
- Date: 2026-12-10
- Summary: A posting setup matrix by customer group and product group routes sales, discount, cost of goods and purchase accounts

## Context

Accounting booked a document line by its account role, so every revenue line
went to the one account that plays `revenue`, whatever the product or the
customer. Only tax lines followed the tax code. Business Central keeps one line
per business group and product group that names the sales, discount, cost of
goods and purchase accounts (report item BS-I23).

## Decision

The `accounting` block gets `accounting_posting_setup`, keyed by tenant,
customer group and product group, where an empty group is the default for every
group, with a sales, sales discount, cost of goods and purchase account. The
function `accounting_posting_account` returns the account of a kind from the
most specific row that names one: product group, then customer group, then the
default. `accounting_post_source` asks it for `revenue`, `cogs` and purchase
`expense` lines, and for a line that names `postingAccount`, before it falls
back to the role. A line that carries a group and finds no row records the
combination in `accounting_posting_gaps`, raises the warning
`ACCOUNTING_POSTING_SETUP_MISSING` and posts to the role account.
`savePostingSetup`, `deletePostingSetup`, `postingSetup`, `postingGaps` and
`resolvePostingAccount` are the client calls. Tax lines still follow the tax
code. The early payment discount on a sale asks for `sales_discount`.

## Alternatives considered

- A column on the invoice line for the account: it fixes the account per
  document and gives the setup page nothing to show.
- New account roles for discount and purchase: the role list is a check
  constraint on a table apps own, and a role is one account per organization,
  which is the problem.
- Unique index on null groups: an empty string keeps the key plain and works
  with `on conflict` on tables an app owns.

## Consequences

An organization can split revenue and cost accounts by group with no change to
the chart roles. No block passes a group yet: invoices need a customer group
and a product group on the document and its lines, which is follow-up work, so
until then the default row is the only one invoices reach. Changing the matrix
never rewrites posted entries.
