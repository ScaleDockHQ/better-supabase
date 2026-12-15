# 1390: Consolidate entities in accounting and post no elimination journal

- Status: accepted
- Date: 2026-12-11
- Summary: Accounting books intercompany charges between entities and consolidates them in a report that posts no elimination journal

## Context

A holding with operating companies, a property group or a firm with a trust
entity keeps several entities in one organization's books. `accounting` has
dimensions, exchange rates, periods and a close, but no way to book a charge
between two entities or to report the group (BS-N21). Sage Intacct makes the
counterparty entity a dimension, and NetSuite OneWorld translates each entity
at a rate per period and rate type and posts the translation difference to a
named account. Accounting packages stay the book of record for most adopters.

## Decision

- Entities are codes in two dimensions, `entity` and `affiliate`, added by
  `setup_accounting_consolidation`. `accounting_entities` holds each entity's
  books currency and an optional legal entity id, and
  `accounting_interentity_accounts` holds the due-from and due-to accounts per
  entity or entity pair. All tables are optional tables of the `accounting`
  module, so apps that adopt their own tables keep working.
- `post_interentity` books both sides of a charge in one transaction and writes
  one link row. Both entries carry the entity and affiliate dimensions.
- Consolidation rates are stored per currency pair, date and rate type
  (average, closing, historical). The settings map each account type to a rate
  type.
- `consolidate_accounting` reads balances, translates them, removes the lines
  that carry an affiliate and returns the consolidated balances, the
  translation difference per entity and the net of the removed lines. It posts
  nothing. An entity in the functional currency is read from the functional
  amounts, any other from the line amounts in its own currency; other lines
  are counted and left out.
- A distinct `accounting.consolidate` permission gates the report.

## Alternatives considered

- Posting an elimination journal in version one. It writes consolidated
  figures into books that belong to the connected package, and it needs a
  reversal story for every re-run.
- A `kind` column on `accounting_dimensions`. It changes a table every
  installed app has, for a distinction two reserved keys carry as well.
- A `consolidation_entity` table per tenant instead of dimension values. It
  would split the books from the dimension reports.

## Consequences

Adopters get intercompany postings and a group report without a second ledger.
Permissions scoped to one group, and entity-restricted roles that read
counterparty lines only through the report, need row scopes by link value
(BS-N13); until then `accounting.consolidate` is tenant scoped. A posted
elimination journal can follow once an adopter keeps the consolidated books
here.

The module adds 14 security definer functions, 12 row triggers and two rate
columns, so the `accounting` entry in `tests/sql/practices-baseline.json`
rises to 402, 90 and 8. The new functions follow the module's existing
pattern of a caller guard in front of every definer body.
