---
"better-supabase": minor
---

Blocks now follow the ScaleDock standards by default (ADR 1357), so an app that installs a block gets keyset paging, Problem Details, principal and actor separation, validated codes and the GDPR defaults without extra work. This release is breaking. Run `better-supabase upgrade`, then `pnpm supabase:diff` or your migration step: module upgrade steps convert stored rows where the shape changed.

**Paging.** Every block list pages by keyset only. `offset`, `skip` and `row_offset` are gone from every list option and SQL function, and the list template refuses `offset`. `ListPage.nextCursor` is an opaque string to pass back as `after`. Lists that ordered by a timestamp alone now break ties on the row id, so a page never repeats or skips rows that share a time.

**HTTP and errors.** A problem's `code` is the stable error code, never the SQLSTATE; the SQLSTATE travels as `sqlstate` only when errors are exposed, and raw database messages, hints, constraint and column names stay on the server. Problem `type` URIs name the code. A 429 uses the IANA quota-exceeded type with `RateLimit` and `RateLimit-Policy` headers. The oRPC fetch handler, Hono, the REST resources, telemetry, maintenance and workflow webhook routes and `methodNotAllowed` all answer `application/problem+json`. REST resources refuse bodies over 1 MiB with 413, answer 201 with `Location` on create and support `ETag`, `If-None-Match` and `If-Match`. The API key header is `api-key` (`x-api-key` is no longer read), the tenant header is `bsb-tenant` and the incoming shared-secret header is `webhook-secret`. A receiver that answers 410 disables its webhook endpoint. Generated entity APIs describe themselves in OpenAPI 3.2.1. A 503 for an unreachable service is titled "Service Unavailable" instead of "Database unreachable".

**Agents, MCP and approvals.** Every MCP tool and `defineTool` needs a `permission` (`null` for public). The tools `gen api` writes name the block's declared permission key, or `null` when the block declares none. Cross-origin MCP requests are refused unless listed in `allowedOrigins`. An agent token without a `tools` claim gets no tools, and agents are read-only by default. `AuthorizationSubject` is always the principal; the agent or client acting for it is `context.actor`. No agent or OAuth client acting for a user can approve, decide, reject, sign off or countersign anything: every approval function refuses it with `ACTOR_APPROVAL_FORBIDDEN`. Outbound MCP tools ask for approval unless they are read-only, and delete, external, pay, publish and access effects always do. Agent checkout needs mandates, hashes request bodies as RFC 8785 canonical JSON and answers an idempotency conflict with 422. The eve `approvalPolicy` files its approval request with `read_only: false`, so it keeps working. `testing/act-cases.json` is version 2: an invalid `act` chain that names an agent may not write.

**Identity.** SSO links and SSO enforcement accept only SAML sign-ins through the organization's own providers; signing up with an email at a verified domain no longer joins the organization. SCIM keys must list the `scim` scope, deactivating the sole owner answers 409, and deprovisioning ends the member's sessions and cancels their pending approvals. Token verifiers accept `RS256`, `PS256`, `ES256` and `Ed25519` by default, and Ed25519 tokens carry `alg` `Ed25519` (RFC 9864). Shared Signals streams need a tenant, and a back-channel logout handler is new.

**Data conventions.** Money columns hold integer minor units with an ISO 4217 currency, ratios are basis points, emails are stored lowercase, phones in E.164, countries in ISO 3166, locales in BCP 47 and time zones as IANA names. Every block table with `updated_at` gets the shared `bsb_updated_at` trigger. Foreign keys state their `on delete`. IBANs are checked by their check digits.

**Privacy and consent.** Mail tracking, people enrichment and call recording transcription are off until the app supplies consent or the GDPR notice and objection source. Sequence emails need an `unsubscribe` option and carry RFC 8058 one-click unsubscribe headers. Data subject requests are due one month after receipt and support restriction and objection. Payroll and CSV exports guard against formula injection.

**Content and files.** Attachment downloads save under the file name unless `inline` is set for a safe type, and the stored type is checked against the file's first bytes. File and drive names are stored in NFC and refuse control and bidi characters. Signatures hash RFC 8785 evidence, record `aal` and `amr` and can be sealed. Reactions accept only RGI emoji. Merge fields escape HTML by default.

**Standards per domain.** Recurrence rules are validated against RFC 5545 in TypeScript and SQL. UBL invoices need a buyer or order reference, use UNCL5305 VAT categories and UN/ECE Rec 20 units. Moderation follows the DSA statement of reasons and Transparency Database fields, and notices need a good-faith statement. Flag evaluation returns OpenFeature `ERROR` reasons. Incident deadlines apply NIS2 to significant incidents, DORA to major ones and the CRA timings. AI guardrails check tool input, tool output and retrieved text; vector searches need the embedding model; AI runs keep their evidence and OpenTelemetry token usage when a chat is deleted.

| Old                                                                       | New                                                             |
| ------------------------------------------------------------------------- | --------------------------------------------------------------- |
| `PromotionDiscount.percent`, column `percent`                             | `discountBps`, column `discount_bps`                            |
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
| header `x-api-key`                                                        | `api-key`                                                       |
| `robotsTxt` in `seo.ts`                                                   | `robotsTxt` in `robots.ts`                                      |
| attachment download `as: false`                                           | `inline: true`                                                  |
| `ListPage.nextCursor: string[]`, `after: string[]`                        | `nextCursor: string`, `after: string`                           |

The pull request lists every block with the standards it follows and each breaking change in full.
