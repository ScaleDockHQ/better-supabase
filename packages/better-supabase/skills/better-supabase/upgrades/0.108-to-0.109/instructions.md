---
from: "0.108"
to: "0.109"
breaking:
  keyset-paging: "Every block list pages by keyset; `offset` is gone."
  problem-details: "HTTP errors are `application/problem+json` with a stable `code`."
  tool-permissions: "Every MCP tool and `defineTool` needs a `permission`."
  actor-approvals: "An agent or OAuth client can't approve, decide, sign off or countersign."
  identity-defaults: "SSO, SCIM and token checks are stricter."
  data-conventions: "Percentages are basis points and money is integer minor units."
  consent-defaults: "Mail tracking, enrichment and transcription are off until the app supplies consent."
  purge-renames: "Hard deletes of deals, tasks and initiatives are called `purge`."
  funding-claim-approval: "With the approvals block, a funding claim needs approval before it is sent."
  shift-assignee-optional: "`userId` and `employeeId` are optional on shift assignments and availability."
codemods: []
---

# 0.108 to 0.109

Run `better-supabase upgrade` and generate the migration for this step: it converts stored rows where a shape changed.

## keyset-paging

`offset`, `skip` and `row_offset` are removed from list options and SQL
functions. `ListPage.nextCursor` and `after` are one opaque string, where they
were `string[]`: pass `nextCursor` back as `after` and never build or parse it.
Cursors a client stored before the upgrade do not work after it.

## problem-details

Change clients that read an error body:

- `code` is the stable error code, never the SQLSTATE. `sqlstate` is there only
  when the app exposes errors.
- The API key header is `api-key` (was `x-api-key`), the tenant header is
  `bsb-tenant`, and the shared secret of an incoming webhook is
  `webhook-secret`. Change every caller before the deploy.
- REST resources refuse a body over 1 MiB with 413 and answer a create with 201
  and `Location`.
- A receiver that answers 410 disables its webhook endpoint.

## tool-permissions

Set the permission key, or `null` for a tool everyone may call. List the
origins of browser clients in `allowedOrigins`. An agent token without a
`tools` claim gets no tools, and agents are read-only by default. Outbound MCP
tools ask for approval unless they only read.

## actor-approvals

Every approval function refuses it with `ACTOR_APPROVAL_FORBIDDEN`. Send the
decision to the person. `AuthorizationSubject` is always the principal; an
authorizer that wants the agent or client reads `context.actor`.

## identity-defaults

- SSO links and enforcement accept only SAML sign-ins through the
  organization's own providers. Signing up with an email at a verified domain
  no longer joins the organization.
- A SCIM key must list the `scim` scope. Deactivating the only owner answers 409.
- Token verifiers accept `RS256`, `PS256`, `ES256` and `Ed25519`. Set the
  algorithms yourself for any other key.

## data-conventions

`better-supabase upgrade` converts the stored rows. In code, multiply
percentages by 100 and rename:

| Old                                                                       | New                                                             |
| ------------------------------------------------------------------------- | --------------------------------------------------------------- |
| `PromotionDiscount.percent`, column `percent`                             | `discountBps`, `discount_bps`                                   |
| `FlagDefinition.rolloutPercentage`, `rollout_percentage`                  | `rolloutBps`, `rollout_bps`                                     |
| `rolloutPercentageAt`                                                     | `rolloutBpsAt`                                                  |
| `FlagSplit.weight`                                                        | `weightBps`                                                     |
| `FlagRolloutStep.percentage`, `FlagRolloutSchedule.finalPercentage`       | `bps`, `finalBps`                                               |
| `flag_rollout_percentage`                                                 | `flag_rollout_bps`                                              |
| warehouse `varianceLimitPct`, `variancePct`, `limitPct`, `maxVariancePct` | `varianceLimitBps`, `varianceBps`, `limitBps`, `maxVarianceBps` |
| column `variance_limit_pct`                                               | `variance_limit_bps`                                            |
| `MarketplaceInvoice.total` number and `currency`                          | `total: Money`, column `total_minor`                            |
| organization `default_rate`                                               | `default_rate_minor`                                            |
| `ProjectCosts.budgetUsed` `{ hours, amount }`                             | `{ hoursBps, amountBps }`                                       |
| `AiUsage.cachedInputTokens`                                               | `cacheReadTokens`                                               |
| `robotsTxt` in `seo.ts`                                                   | `robotsTxt` in `robots.ts`                                      |
| attachment download `as: false`                                           | `inline: true`                                                  |

Emails are stored in lower case, phones in E.164, countries in ISO 3166,
locales in BCP 47 and time zones as IANA names. Normalize what your own code
writes to block tables.

## consent-defaults

Supply the consent, or the notice and objection source, for mail tracking,
people enrichment and call transcription. Sequence emails need an
`unsubscribe` option. Attachment downloads save as a file unless `inline` is
set for a safe type, and merge fields escape HTML.

## purge-renames

The old names still work here and are gone in 0.118, so rename them now:

| Old                                                         | New                                                |
| ----------------------------------------------------------- | -------------------------------------------------- |
| `deals.remove(id)`, SQL `delete_deal`                       | `deals.purge(id)`, `purge_deal`                    |
| `tasks.remove(id)`, SQL `delete_task`, `delete_tasks`       | `tasks.purge(id)`, `purge_task`, `purge_tasks`     |
| `tasks.bulk(ids, "remove")`                                 | `tasks.bulk(ids, "purge")`                         |
| SQL `remove_initiative`                                     | `projects.purgeInitiative(id)`, `purge_initiative` |
| events `deal.deleted`, `task.deleted`, `initiative.deleted` | `deal.purged`, `task.purged`, `initiative.purged`  |

Rename the events in webhook subscriptions and automations too.

## funding-claim-approval

Only for apps with both blocks. Call `requestClaimApproval` and wait for the
decision before `send`; `markSent` fails with
`FUNDING_CLAIM_APPROVAL_REQUIRED` until then. `upgrade` adds the column
`approval_id`.

## shift-assignee-optional

Only one of the two is set, so handle a missing `userId`.
