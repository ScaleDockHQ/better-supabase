---
from: "0.97"
to: "0.98"
breaking:
  upgrade-floor: "Upgrades start at 0.95; an older install is refused."
  block-method-aliases: "Every deprecated block method is gone; the paged method replaces it."
  api-key-scopes: "A caller can create or rotate an API key only with scopes they hold."
  auth-and-adapter-aliases: "Five deprecated auth and adapter names are gone."
  stripe-sync-engine-1: "The billing module reads only Stripe Sync Engine 1.x tables."
codemods: []
---

# 0.97 to 0.98

## upgrade-floor

`upgrade` and `upgrade --check` refuse SQL modules older than 0.95 wrote.
Below 0.95, run `npx better-supabase@0.95 upgrade`, apply its migrations, then
come back to this step.

The codemods `naming`, `extra-columns`, `owned-columns`, `config`,
`blocks-list`, `record-types`, `table-tags`, `declared-rows`,
`doctor-baseline`, `table-modules`, `account-calls`, `server-imports` and
`generators` are gone too. Run the ones you still need with 0.95. A moved
config key now fails as an unknown key.

## block-method-aliases

The type checker finds each one. Replace it:

| Block               | Removed                                               | Use                                                 |
| ------------------- | ----------------------------------------------------- | --------------------------------------------------- |
| accounting          | `accounts`, `entries`                                 | `accountPage`, `entryPage`                          |
| advisories          | `vulnerabilities`, `advisories`                       | `pageVulnerabilities`, `page`                       |
| agent-checkout      | `listSessions`, `listMandates`                        | `sessionPage`, `mandatePage`                        |
| ai-evals            | `datasets.get`, `runs.get`                            | `datasets.getDataset`, `runs.getRun`                |
| ai-keys             | `batches.get`                                         | `batches.getBatch`                                  |
| assets              | `assets`                                              | `page`                                              |
| audit-files         | `AuditLedgerSource.accounts`                          | `accountPage({ organizationId, after?, limit? })`   |
| banking             | `accounts`, `paymentBatches`                          | `accountPage`, `batchPage`                          |
| billable-time       | `listRates`                                           | `ratePage`                                          |
| calendar            | `listCalendars`                                       | `pageCalendars`                                     |
| channels            | `get`                                                 | `getChannel`                                        |
| compliance          | `frameworks`, `evidenceTasks`, `policies`             | `frameworkPage`, `evidenceTaskPage`, `policyPage`   |
| consents            | `purposes`                                            | `purposePage`                                       |
| contacts            | `listCompanies`, `listPeople`                         | `companyPage`, `personPage`                         |
| contacts            | `getCompany`, `getPerson`                             | `companyById`, `personById`                         |
| contracts           | `obligations`                                         | `obligationPage`                                    |
| custom-fields       | `listDefinitions`, `setMany`                          | `page` with `filters: { entity: [...] }`, `bulkSet` |
| data-lifecycle      | `dataSubjectRequests`                                 | `subjectRequestPage`                                |
| dispatch, shipments | `getOrNotFound`                                       | `get`                                               |
| document-templates  | `listTemplates`                                       | `templatePage`                                      |
| drive               | `shareMany`, `documents`                              | `bulkShare`, `documentPage`                         |
| expenses            | `categories`, `listExpenses`                          | `categoryPage`, `expensePage`                       |
| filespace           | `shareMany`                                           | `bulkShare`                                         |
| forms               | `listSubmissions`                                     | `submissionPage`                                    |
| inbox               | `conversations.get`                                   | `conversations.getConversation`                     |
| inventory           | `levels`, `movements`                                 | `levelPage` (`filters.variantId`), `movementPage`   |
| lims                | `listMethods`                                         | `methodPage`                                        |
| mail-sync           | `accounts`, `threads`, `thread`                       | `accountPage`, `threadPage`, `getThread`            |
| maintenance         | `listMeters`                                          | `meterPage`                                         |
| manufacturing       | `listBoms`, `workCenters`                             | `bomPage`, `workCenterPage`                         |
| messaging           | `conversations`                                       | `conversationPage`                                  |
| observations        | `definitions`                                         | `pageDefinitions`                                   |
| posts               | `boards`, `get`                                       | `boardPage`, `getPost`                              |
| qualifications      | `types`                                               | `typePage`                                          |
| reminders           | `listForCaller`                                       | `page`                                              |
| segments            | `get`                                                 | `getSegment`                                        |
| sequences           | `enrollments`                                         | `enrollmentPage`                                    |
| sso                 | `domains`, `providers`                                | `domainPage`, `providerPage`                        |
| tills               | `listTills`                                           | `tillPage`                                          |
| warehouse           | `listPickWaves`, `listPutawayRules`, `listCountPlans` | `pickWavePage`, `putawayRulePage`, `countPlanPage`  |
| workflow-editor     | `definitions.get`                                     | `definitions.getDefinition`                         |

These change what a missing row answers, so check the branch after the call:

- `companyById`, `personById`, `datasets.getDataset` and `get` of dispatch and
  shipments answer `not_found` where the old one gave `null` or `undefined`.
- `status()` of `better-supabase/ai-sdk/batches` returns a `not_found` error
  instead of `undefined`.
- `evidenceTaskPage` takes `filters: { overdue: ["true"] }` for `overdueOnly`,
  and `expensePage` has no `employeeId` filter.

## api-key-scopes

`create_api_key` and `rotate_api_key` refuse other scopes with
`API_KEY_SCOPE_NOT_HELD`. A scope that is no permission key, such as
`deals:read`, is held by nobody.

1. Find the forms and routes that create keys. Offer permission keys the user
   holds, or create the key with the service role after your own check of the
   caller.
2. Run `better-supabase upgrade`, generate a migration, then run
   `better-supabase add --adopt`.
3. Stored keys keep their scopes. The query in the api-keys docs page, under
   "Keys created before this check", lists the ones to revoke or rotate.

## auth-and-adapter-aliases

| Removed                                                  | Use                                                |
| -------------------------------------------------------- | -------------------------------------------------- |
| `LEGACY_PERMISSION_CAP_CLAIM`, claim `bs_permission_cap` | `PERMISSION_CAP_CLAIM`, claim `bsb_permission_cap` |
| `AuthorizationProvider.functions.canApprove`             | nothing; `isApprover` decides                      |
| `AuthorizationProvider.approvals.distinctApprover`       | nothing; the requester is always refused           |
| `VercelSandboxCreateOptions.runtime`                     | `image`                                            |
| WebMCP through `navigator.modelContext`                  | `document.modelContext`, or pass `modelContext`    |

If your access token hook writes the old claim, change it before the deploy.

## stripe-sync-engine-1

Only for apps that use the Stripe Sync Engine. On 0.48 tables the module fails
with `column "_raw_data" does not exist`. Do this before the upgrade:

1. Install `@stripe/sync-engine@1.0.32` and run its `runMigrations`. The first
   run recreates the `stripe` schema, so recreate your views and foreign keys
   on it.
2. Create the client with `await StripeSync.create(...)`.
3. Send `entitlements.active_entitlement_summary.updated` to
   `sync.webhook.handleAnyEvent`.
4. Backfill with `sync.fullSync()`.
