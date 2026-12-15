# 1292: Define the block list surface in one living record

- Status: accepted (living record)
- Date: 2026-12-06
- Summary: The block list surface: page, facets, count, keyset paging, sorts and exports (living record)
- Absorbs: 0642, 0660, 0662, 0672, 0749, 0759, 0769, 0779, 0789, 0896, 0923,
  0924, 0939, 0951, 1071, 1077

## Context

The list surface (a keyset page, facets, a count, sorts, CSV export, paging
from ids and the organization per call) reached the blocks one lane at a time.
Each lane wrote its own ADR, so the contract a block must meet was spread over
sixteen records, several of which describe a state the code has since left:
lists they deferred have moved, and options they removed came back. A reader
had to replay the rollout to learn the rule.

This record states the current contract once and keeps the rollout as history.
The absorbed ADRs stay readable in `docs/decisions/archive/` under their own
numbers, because code comments and docs pages cite them; the ledger below says
what each number decided. ADRs this record builds on but does not absorb (0637
for the keyset template, 0689 and 0690 for the surface types, 0855 and 1029 for
the entity export, 0859, 0869 and 0890 for entity pages) stay where they are.

## Decision

The list surface has two layers that share their vocabulary. A block list is
built with `entityList` over one SQL list function. An app table list is built
with `defineListQuery` in `better-supabase/list` over the repository. The
generated entity page (`defineEntityPage`, `defineEntityListQuery`) reads
either one. The user-facing pages are
`apps/docs/content/docs/(docs)/(data)/platform/list.mdx` and
`apps/docs/content/docs/(reference)/extending/block-lists.mdx`.

### Block lists

**Methods.** A list entity has `page`, `facets` and `count`, and `entityList`
in `packages/better-supabase/src/core/entity-list.ts` adds `export`. Its type
is `ExportableEntityList<Item, Extra>`, a superset of `EntityList`. Every entity
with a list also has `get(id)`, which returns the row the list returns for that
id or a `not_found` error, never an empty success (`foundOrNotFound`,
`foundRow`). `list` stays as the capped convenience, and a block that adopts
the contract keeps its old call: a renamed or replaced read is `@deprecated`
until the next minor (today 0.70) with an entry in the migration guide
([1077](archive/1077-define-the-block-list-contract-once.md)). Blocks that
paged before the contract keep their method names (`rfqPage`, `sessionPage`,
`planPage` and the rest) beside `<x>Facets` and `<x>Count`
([0642](archive/0642-move-offset-lists-onto-the-keyset-template.md),
[0660](archive/0660-move-the-remaining-offset-lists-onto-the-keyset-template.md),
[0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)).

**Options.** `PageOptions` in `src/core/block-helpers.ts` holds `q`, `sort`,
`filters` (a name to a list of values, any of which matches), `after` and
`limit`. `EntityPageOptions` adds `offset` and `total`. `FacetOptions` takes
`q`, `filters` and the facets to count, and `CountOptions` takes `q` and
`filters`. `listFilters` checks every sort, filter, facet and `q` against the
entity's `EntityListSurface` (`sorts`, `facets`, `filters`, `search`) and
returns `invalid_input` without calling the database. The manifest's
`entities.<key>` declares the same names from the block's `lists.ts`, and
`tests/blocks/list-surface.test.ts` fails when the manifest and the rendered
SQL disagree
([0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)).
An entity without `search` refuses `q`
([0759](archive/0759-roll-the-list-surface-out-to-inspections-meetings-and-warranty.md)).

**One SQL function.** `page`, `facets` and `count` call the same function with
`{ tenant, filters }`, so a page, its facet counts and its count describe the
same rows. The function is built from `src/sql/list-template.ts`: `listDeclare`
and `listBody` for the page, `filterAny` for a list filter (a scalar is a list
of one, and a missing or empty filter matches every row), `filterFirst` for a
date or single value, `filterFlag` for a flag filter that takes `["true"]`,
`searchPattern` for `q` and `filterHasInvalid` to refuse a value that is not a
uuid ([0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md),
[0951](archive/0951-roll-the-list-surface-out-to-the-work-and-collaboration-lists.md)).
The one argument shape is `(tenant, filters jsonb)`; a positional list function
moved to it in place where it had no outside callers
([0769](archive/0769-roll-the-list-contract-out-to-the-commerce-blocks.md),
[0789](archive/0789-roll-the-list-surface-out-to-content-and-tenancy-blocks.md),
[0939](archive/0939-take-the-organization-per-call-in-the-shared-list-surface.md)).

**Sibling page functions.** A list function with positional arguments that
apps call over RPC keeps its signature, and the entity gains a sibling
`page_<entities>(tenant, filters jsonb)` that `entityList` reads through its
`fn` option, while `list` keeps calling the old function. `pageFunction` in
`list-template.ts` renders a sibling with its permission check. The two
functions share the row JSON, and the positional one retires in a breaking SQL
release ([0779](archive/0779-sibling-page-functions-for-positional-lists.md),
[0924](archive/0924-page-the-open-invitations-in-sql.md),
[0951](archive/0951-roll-the-list-surface-out-to-the-work-and-collaboration-lists.md)).
A sibling runs as the caller or as `security definer` with the same permission
check and row rule as the list beside it.

**Keyset paging.** A page is `ListPage<Item>`: `items`, `hasMore` and
`nextCursor`, which is `null` exactly when `hasMore` is false and goes back as
`after`. Every sort ends on the row id, a nullable sort key is wrapped in
`coalesce` with a matching expression index, and a cursor is valid only for the
sort it came from
([0642](archive/0642-move-offset-lists-onto-the-keyset-template.md),
[0660](archive/0660-move-the-remaining-offset-lists-onto-the-keyset-template.md),
[0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)).
`offset` stays for callers that show page numbers, and `after` with `offset`
is refused. The page size defaults to 50 and stops at 200 unless the list sets
`defaultLimit` and `maxLimit`.

**Sorts.** The SQL function declares named `sorts`, and renders one read per
sort and direction so each order seeks into its own index; `direction`
replaces the first key's direction
([0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)).
`PageOptions.sort` is one `PageSort` or a list of up to `MAX_PAGE_SORTS` (3),
each declared and no column twice. `entityList` sends the SQL function the
first term, and the page reports `sorted: { applied, ignored }`, so a term the
block cannot honor is never dropped silently. The cursor is the applied term's
cursor. `sortLists` on an entity page makes `gen` write one btree index per
list of columns, and doctor rule BS636 reports a missing one
([0896](archive/0896-accept-a-list-of-sorts-in-page-options.md)). Every block
orders by the first term today; an `app.reads` entity may read every term.

**Facets.** The SQL function declares `facets` as SQL expressions, and
`facets(options)` returns `readonly FacetResult[]`, each value with a `Count`,
counted under the page's own `q` and filters. A facet returns at most 100
values ([0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)).

**Count.** `count(options)` returns `Count`, `{ value, exact }`. The count and
each facet scan at most `totalCap` rows (`LIST_TOTAL_CAP`, 10,000 by default,
100,000 at most) and report `exact: false` when they stopped there
([0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md),
[1077](archive/1077-define-the-block-list-contract-once.md)). `total: true` on
`page` still adds `total` and `totalCapped` under the same cap.

**Organization per call.** `EntityListSpec.tenant` is a resolver
`(organizationId?) => AsyncResult<string | undefined>`. A block with a `tenant`
option passes `() => requireTenant(options.tenant)`; a per-call list passes
`tenantOrOption(options.tenant)`, where the call's `organizationId` wins, then
the block's `tenant`, and neither fails with `TENANT_REQUIRED` before any
request. `Extra` types the options of all three reads: `TenantOption` makes
`organizationId` optional and `RequiredTenantOption` requires it.
`organizationId` is always the `tenant` argument and never a SQL filter
([0939](archive/0939-take-the-organization-per-call-in-the-shared-list-surface.md),
[0924](archive/0924-page-the-open-invitations-in-sql.md)). `noTenant` serves a
platform list with no organization and `optionalTenant` a list whose rows may
be system rows (prompts)
([1071](archive/1071-list-reads-on-the-ai-blocks.md),
[1077](archive/1077-define-the-block-list-contract-once.md)). On a generated
entity page, `tenantOption: "organizationId"` passes the request's tenant.

**CSV export.** `export(options)` streams the rows `page` returns for the same
`q`, filters and sort through `exportCsv` in `src/core/entity-export.ts` (ADRs
0855 and 1029). It follows the applied sort of
[0896](archive/0896-accept-a-list-of-sorts-in-page-options.md).

**Conformance.** `testBlockList` in `better-supabase/testing`
(`src/testing/kits/block-list.ts`) runs against seeded rows and checks the
cursor walk, the limit, each sort and a list of sorts with its report, an array
filter as the union of its values, `q`, `count` against the page, facet counts
and `get` for a known and an unknown id. Each block family's client test runs
it ([1077](archive/1077-define-the-block-list-contract-once.md)).

### App table lists

`defineListQuery` in `src/list/list-query.ts` gives an app table the same
reads over the repository. Its per-call options are `ListExtra`: `select`,
`include`, `where`, `count` (a `CountMode` of `exact`, `planned` or
`estimated`), `facetCounts` and `facetCountMode`. A facet may be a relation,
`{ relation, column }`, which filters through `some` or the related row and has
no counts. `freeSort` from `better-supabase/list/order` adds up to three
`column:direction` pairs as `order`, ending in the tiebreak column. The
`@bsb buckets` tag and `listDateBuckets` from `better-supabase/list/buckets`
count rows per date bucket through a `security invoker` function
([0672](archive/0672-list-relation-facets-free-sort-and-date-buckets.md)).
`exportListCsv` from `better-supabase/list/export` streams a cursor list as RFC
4180 CSV with a formula guard (page size 1 to 1,000, default 500; `maxRows`
default 100,000), and `pageFromIds` builds a cursor page from a page of ids and
an id function, in id order, dropping hidden rows
([0662](archive/0662-export-list-csv-and-page-lists-from-ids.md)).

### Rules for new work

A block that adds a list follows this record: `entityList`, a `lists.ts`
surface spread into the manifest, the list template in SQL, `get(id)`, a
`testBlockList` run, and a row in `tests/blocks/list-surface.test.ts`. A list
option that has a per-call form also changes `ListExtra`, `list.mdx` and the
config's own doc comment, as the AGENTS.md table says, and a block list option
changes `PageOptions` and `block-lists.mdx`. Moving more blocks onto the
contract is a commit with a changeset, not a new ADR. A change to the contract
edits this record; a change that reverses one of its decisions is a new ADR
that supersedes that part and is linked from here.

## Rollout

| ADR                                                                                    | Blocks or scope                                                                       | What it added                                                                       |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| [0642](archive/0642-move-offset-lists-onto-the-keyset-template.md)                     | `rfqs`, `lims`, `tills`, `maintenance` calibrations                                   | Keyset paging through the template and typed page methods                           |
| [0660](archive/0660-move-the-remaining-offset-lists-onto-the-keyset-template.md)       | `agent-checkout`, `warehouse`, `appraisals`, `dam`, `maintenance` plans               | Keyset paging, the `coalesce` form for nullable sort keys                           |
| [0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)     | The nine keyset blocks and `risks`                                                    | `page`, `facets`, `count` over one SQL function, `entityList`                       |
| [0759](archive/0759-roll-the-list-surface-out-to-inspections-meetings-and-warranty.md) | `inspections`, `meetings`, `warranty`                                                 | The contract, and `get` on warranty claims                                          |
| [0769](archive/0769-roll-the-list-contract-out-to-the-commerce-blocks.md)              | Commissions, periods, referrals, production orders, leases, shipments, gifts, pledges | The contract, with positional functions moved to `(tenant, filters jsonb)` in place |
| [0779](archive/0779-sibling-page-functions-for-positional-lists.md)                    | `sequences`, `payroll`, `passes`, `enrollments`, `prescriptions`                      | Sibling `page_<entities>` functions for positional lists                            |
| [0789](archive/0789-roll-the-list-surface-out-to-content-and-tenancy-blocks.md)        | `legal-entities`, `courses`, `content`                                                | The contract, with a SQL cap on `list`                                              |
| [0923](archive/0923-page-the-open-invitations-in-memory.md)                            | `organizations` invitations                                                           | An in-memory page, superseded by 0924                                               |
| [0924](archive/0924-page-the-open-invitations-in-sql.md)                               | `organizations` invitations                                                           | `page_organization_invitations` and a `tenant` option                               |
| [0939](archive/0939-take-the-organization-per-call-in-the-shared-list-surface.md)      | `domains`, `forms`, `imports`, `access-requests`                                      | The organization per call in `entityList`                                           |
| [0951](archive/0951-roll-the-list-surface-out-to-the-work-and-collaboration-lists.md)  | `guests`, `dispatch`, `incidents`, `approvals`, `assets`, `cases`, `deadlines`        | Seven sibling functions, `searchPattern` and `filterHasInvalid`                     |
| [1071](archive/1071-list-reads-on-the-ai-blocks.md)                                    | `prompts`, `ai-evals`, `ai-guardrails`                                                | Keyset `list` reads, since replaced by the full contract                            |
| [1077](archive/1077-define-the-block-list-contract-once.md)                            | Every block                                                                           | The contract table, `get(id)`, `testBlockList` and the deprecation rule             |

## Ledger

| ADR                                                                                    | Decision                                                                                                                                                                                                               |
| -------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [0642](archive/0642-move-offset-lists-onto-the-keyset-template.md)                     | Four offset lists move onto the keyset template with typed page methods, `after` and `offset` do not combine, and doctor rule BS633 reports app row triggers whose function never calls `better_supabase.importing()`. |
| [0660](archive/0660-move-the-remaining-offset-lists-onto-the-keyset-template.md)       | Six more lists move, nullable sort keys use `coalesce` with an expression index, the plans `due` filter moves into the query, and the import issue and diff lists keep their positional signature.                     |
| [0662](archive/0662-export-list-csv-and-page-lists-from-ids.md)                        | `better-supabase/list/export` ships `exportListCsv`, which streams a cursor list as CSV with a formula guard, and `pageFromIds`, which builds a page from ids in order.                                                |
| [0672](archive/0672-list-relation-facets-free-sort-and-date-buckets.md)                | `defineListQuery` gains relation facets without counts, the `freeSort` plugin in `better-supabase/list/order`, and date buckets through the `buckets` tag and `better-supabase/list/buckets`.                          |
| [0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)     | One SQL list function serves `page`, `facets` and `count` through `entityList`, with list filters, named sorts per index, facets of at most 100 values and a count capped at 10,000 with `exact`.                      |
| [0759](archive/0759-roll-the-list-surface-out-to-inspections-meetings-and-warranty.md) | Inspections, meetings and warranty take the contract, an entity without `search` refuses `q`, and warranty gains `get`.                                                                                                |
| [0769](archive/0769-roll-the-list-contract-out-to-the-commerce-blocks.md)              | The commerce lists take the contract, and four positional list functions change in place to `(tenant, filters jsonb)` because only the blocks called them.                                                             |
| [0779](archive/0779-sibling-page-functions-for-positional-lists.md)                    | A list function with positional arguments keeps its signature and gains a sibling `page_<entities>(tenant, filters jsonb)` that `entityList` reads.                                                                    |
| [0789](archive/0789-roll-the-list-surface-out-to-content-and-tenancy-blocks.md)        | Legal entities, courses and content entries take the contract, `list` gets a SQL cap, and lists that take the organization per call, are scoped to the caller or are child lists wait.                                 |
| [0896](archive/0896-accept-a-list-of-sorts-in-page-options.md)                         | `PageOptions.sort` accepts up to three terms, `entityList` applies the first and reports the rest in `sorted`, and `sortLists` drives generated indexes and doctor rule BS636.                                         |
| [0923](archive/0923-page-the-open-invitations-in-memory.md)                            | The open invitations are paged in the client; superseded by 0924.                                                                                                                                                      |
| [0924](archive/0924-page-the-open-invitations-in-sql.md)                               | `page_organization_invitations` pages the open invitations in SQL beside the old function, and `OrganizationsOptions` gains `tenant`.                                                                                  |
| [0939](archive/0939-take-the-organization-per-call-in-the-shared-list-surface.md)      | `entityList` takes the organization per call through a tenant resolver, `tenantOrOption`, `TenantOption` and `RequiredTenantOption`, and four blocks move.                                                             |
| [0951](archive/0951-roll-the-list-surface-out-to-the-work-and-collaboration-lists.md)  | Seven work and collaboration entities take the contract through sibling functions, and `searchPattern` and `filterHasInvalid` join the list template.                                                                  |
| [1071](archive/1071-list-reads-on-the-ai-blocks.md)                                    | The service-role AI blocks gain keyset `list` reads of their main entity with `organizationId`, `limit` and `after`, run as `security invoker`.                                                                        |
| [1077](archive/1077-define-the-block-list-contract-once.md)                            | Every block list offers `page`, `q`, `sort`, `filters`, `after`, `limit`, `facets`, `count` and `get(id)`, proved by `testBlockList`, and adopting it never renames a call.                                            |

### Where the code has moved on

- [0749](archive/0749-implement-page-facets-and-count-over-the-sql-list-function.md)
  removed `total` and `totalCap` from the page options. `EntityPageOptions`
  has `offset` and `total` again, and `ListPage` carries `total` and
  `totalCapped`.
- [0789](archive/0789-roll-the-list-surface-out-to-content-and-tenancy-blocks.md)
  and [0939](archive/0939-take-the-organization-per-call-in-the-shared-list-surface.md)
  kept `sso` off the contract. Its domains and providers now page through
  `page_organization_domains` and `page_sso_providers` with
  `RequiredTenantOption`; only the SCIM resources keep RFC 7644 paging.
- [0951](archive/0951-roll-the-list-surface-out-to-the-work-and-collaboration-lists.md)
  deferred `tasks` and `posts`. Both now read `page_tasks`, `page_projects`,
  `page_posts` and `page_post_boards`.
- [1071](archive/1071-list-reads-on-the-ai-blocks.md) said the AI reads take no
  `q`, sorts, filters or counts. `prompts`, `ai-evals` and `ai-guardrails` now
  have the full contract over `page_prompts`, `page_eval_datasets`,
  `page_eval_runs`, `page_guardrail_policies` and `page_guardrail_decisions`,
  and their `list` reads are `@deprecated` until 0.70.
- [0660](archive/0660-move-the-remaining-offset-lists-onto-the-keyset-template.md)
  kept `list_import_issues` and `list_import_diff` positional. They still are,
  with an `after` argument added beside `row_offset`, and they do not use the
  template.

## Alternatives considered

- Keep one ADR per lane: the contract stays spread over sixteen records, and
  each new lane repeats the recipe with its own drift.
- Mark the old ADRs superseded and leave them in place: the index keeps sixteen
  rows for one decision, and readers still have to replay them.
- Fold the contract into the docs pages only: the docs say what to call, not
  why a choice was made or what was rejected.

## Consequences

One record answers what a block list must offer, and the docs pages and
`ListExtra` stay the place for option detail. Old ADR numbers in comments and
docs still resolve through `archive/` and the ledger. This record must change
with the contract, so a pull request that changes `entityList`, `PageOptions`,
`ListExtra` or `list-template.ts` behavior also edits it. Revisit the layout if
the two layers (block lists and app table lists) diverge enough to need
separate records.
