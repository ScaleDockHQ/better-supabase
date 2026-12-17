import {
  type RpcClient,
  defineBlocks,
  rpcTransport,
} from "better-supabase/blocks";
import { projectsBlock } from "better-supabase/blocks/projects";
import { permissionsBlock } from "better-supabase/blocks/permissions";
import { accessRequestsBlock } from "better-supabase/blocks/access-requests";
import { accountingBlock } from "better-supabase/blocks/accounting";
import { agentsBlock } from "better-supabase/blocks/agents";
import { aiCacheBlock } from "better-supabase/blocks/ai-cache";
import { aiChatBlock } from "better-supabase/blocks/ai-chat";
import { aiEvalsBlock } from "better-supabase/blocks/ai-evals";
import { aiFilesBlock } from "better-supabase/blocks/ai-files";
import { aiGuardrailsBlock } from "better-supabase/blocks/ai-guardrails";
import { aiKeysBlock } from "better-supabase/blocks/ai-keys";
import { aiSchedulesBlock } from "better-supabase/blocks/ai-schedules";
import { announcementsBlock } from "better-supabase/blocks/announcements";
import { apiKeysBlock } from "better-supabase/blocks/api-keys";
import { approvalsBlock } from "better-supabase/blocks/approvals";
import { attachmentsBlock } from "better-supabase/blocks/attachments";
import { auditBlock } from "better-supabase/blocks/audit";
import { billingBlock } from "better-supabase/blocks/billing";
import { bookingsBlock } from "better-supabase/blocks/bookings";
import { bulkActionsBlock } from "better-supabase/blocks/bulk-actions";
import { calendarBlock } from "better-supabase/blocks/calendar";
import { carePlansBlock } from "better-supabase/blocks/care-plans";
import { catalogBlock } from "better-supabase/blocks/catalog";
import { collectionsBlock } from "better-supabase/blocks/collections";
import { commentsBlock } from "better-supabase/blocks/comments";
import { connectorsBlock } from "better-supabase/blocks/connectors";
import { customFieldsBlock } from "better-supabase/blocks/custom-fields";
import { dataLifecycleBlock } from "better-supabase/blocks/data-lifecycle";
import { dealsBlock } from "better-supabase/blocks/deals";
import { documentsBlock } from "better-supabase/blocks/documents";
import { domainsBlock } from "better-supabase/blocks/domains";
import { duplicatesBlock } from "better-supabase/blocks/duplicates";
import { reviewsBlock } from "better-supabase/blocks/reviews";
import { leaveBlock } from "better-supabase/blocks/leave";
import { ledgerBlock } from "better-supabase/blocks/ledger";
import { assetsBlock } from "better-supabase/blocks/assets";
import { scoresBlock } from "better-supabase/blocks/scores";
import { moderationBlock } from "better-supabase/blocks/moderation";
import { enrollmentsBlock } from "better-supabase/blocks/enrollments";
import { guestsBlock } from "better-supabase/blocks/guests";
import { passesBlock } from "better-supabase/blocks/passes";
import { billableTimeBlock } from "better-supabase/blocks/billable-time";
import { leasesBlock } from "better-supabase/blocks/leases";
import { ownerStatementsBlock } from "better-supabase/blocks/owner-statements";
import { financingBlock } from "better-supabase/blocks/financing";
import { timeRulesBlock } from "better-supabase/blocks/time-rules";
import { publicHolidaysBlock } from "better-supabase/blocks/public-holidays";
import { attendanceBlock } from "better-supabase/blocks/attendance";
import { sickLeaveBlock } from "better-supabase/blocks/sick-leave";
import { projectBudgetsBlock } from "better-supabase/blocks/project-budgets";
import { rentalsBlock } from "better-supabase/blocks/rentals";
import { paymentsBlock } from "better-supabase/blocks/payments";
import { connectionsBlock } from "better-supabase/blocks/connections";
import { customObjectsBlock } from "better-supabase/blocks/custom-objects";
import { subscriptionsBlock } from "better-supabase/blocks/subscriptions";
import { storedValueBlock } from "better-supabase/blocks/stored-value";
import { creditsBlock } from "better-supabase/blocks/credits";
import { reportsBlock } from "better-supabase/blocks/reports";
import { syncBlock } from "better-supabase/blocks/sync";
import { fieldAccessBlock } from "better-supabase/blocks/field-access";
import { rowScopesBlock } from "better-supabase/blocks/row-scopes";
import { expensesBlock } from "better-supabase/blocks/expenses";
import { donationsBlock } from "better-supabase/blocks/donations";
import { dispatchBlock } from "better-supabase/blocks/dispatch";
import { shipmentsBlock } from "better-supabase/blocks/shipments";
import { contractsBlock } from "better-supabase/blocks/contracts";
import { complianceBlock } from "better-supabase/blocks/compliance";
import { acknowledgementsBlock } from "better-supabase/blocks/acknowledgements";
import { incidentsBlock } from "better-supabase/blocks/incidents";
import { coursesBlock } from "better-supabase/blocks/courses";
import { sequencesBlock } from "better-supabase/blocks/sequences";
import { leadScoringBlock } from "better-supabase/blocks/lead-scoring";
import { postsBlock } from "better-supabase/blocks/posts";
import { contentBlock } from "better-supabase/blocks/content";
import { qualificationsBlock } from "better-supabase/blocks/qualifications";
import { risksBlock } from "better-supabase/blocks/risks";
import { casesBlock } from "better-supabase/blocks/cases";
import { inspectionsBlock } from "better-supabase/blocks/inspections";
import { meetingsBlock } from "better-supabase/blocks/meetings";
import { maintenanceBlock } from "better-supabase/blocks/maintenance";
import { damBlock } from "better-supabase/blocks/dam";
import { limsBlock } from "better-supabase/blocks/lims";
import { appraisalsBlock } from "better-supabase/blocks/appraisals";
import { warehouseBlock } from "better-supabase/blocks/warehouse";
import { warrantyBlock } from "better-supabase/blocks/warranty";
import { rfqsBlock } from "better-supabase/blocks/rfqs";
import { tillsBlock } from "better-supabase/blocks/tills";
import { periodsBlock } from "better-supabase/blocks/periods";
import { deadlinesBlock } from "better-supabase/blocks/deadlines";
import { commissionsBlock } from "better-supabase/blocks/commissions";
import { referralsBlock } from "better-supabase/blocks/referrals";
import { agentCheckoutBlock } from "better-supabase/blocks/agent-checkout";
import { clinicalDecisionSupportBlock } from "better-supabase/blocks/clinical-decision-support";
import { ePrescribingBlock } from "better-supabase/blocks/e-prescribing";
import { advisoriesBlock } from "better-supabase/blocks/advisories";
import { manufacturingBlock } from "better-supabase/blocks/manufacturing";
import { bankingBlock } from "better-supabase/blocks/banking";
import { legalEntitiesBlock } from "better-supabase/blocks/legal-entities";
import { fundingBlock } from "better-supabase/blocks/funding";
import { payrollExportBlock } from "better-supabase/blocks/payroll-export";
import { taxBlock } from "better-supabase/blocks/tax";
import { documentTemplatesBlock } from "better-supabase/blocks/document-templates";
import { documentLifecycleBlock } from "better-supabase/blocks/document-lifecycle";
import { documentLinksBlock } from "better-supabase/blocks/document-links";
import { printFormatsBlock } from "better-supabase/blocks/print-formats";
import { shiftsBlock } from "better-supabase/blocks/shifts";
import { consentsBlock } from "better-supabase/blocks/consents";
import { observationsBlock } from "better-supabase/blocks/observations";
import { medicationsBlock } from "better-supabase/blocks/medications";
import { driveBlock } from "better-supabase/blocks/drive";
import { employeesBlock } from "better-supabase/blocks/employees";
import { activitiesBlock } from "better-supabase/blocks/activities";
import { entitlementsBlock } from "better-supabase/blocks/entitlements";
import { fieldEncryptionBlock } from "better-supabase/blocks/field-encryption";
import { flagsBlock } from "better-supabase/blocks/flags";
import { formsBlock } from "better-supabase/blocks/forms";
import { signaturesBlock } from "better-supabase/blocks/signatures";
import { hiringBlock } from "better-supabase/blocks/hiring";
import { identitiesBlock } from "better-supabase/blocks/identities";
import { importsBlock } from "better-supabase/blocks/imports";
import { inboxBlock } from "better-supabase/blocks/inbox";
import { inventoryBlock } from "better-supabase/blocks/inventory";
import { invoicesBlock } from "better-supabase/blocks/invoices";
import { idempotencyBlock } from "better-supabase/blocks/queue";
import { promptsBlock } from "better-supabase/blocks/prompts";
import { queueBlock } from "better-supabase/blocks/queue";
import { rateLimitBlock } from "better-supabase/blocks/queue";
import { webhookInboxBlock } from "better-supabase/blocks/queue";
import { knowledgeBlock } from "better-supabase/blocks/knowledge";
import { memoryBlock } from "better-supabase/blocks/memory";
import { messagingBlock } from "better-supabase/blocks/messaging";
import { channelsBlock } from "better-supabase/blocks/channels";
import { timelineBlock } from "better-supabase/blocks/timeline";
import { mailSyncBlock } from "better-supabase/blocks/mail-sync";
import { segmentsBlock } from "better-supabase/blocks/segments";
import { telephonyBlock } from "better-supabase/blocks/telephony";
import { campaignsBlock } from "better-supabase/blocks/campaigns";
import { assignmentBlock } from "better-supabase/blocks/assignment";
import { enrichmentBlock } from "better-supabase/blocks/enrichment";
import { fieldHistoryBlock } from "better-supabase/blocks/field-history";
import { forecastsBlock } from "better-supabase/blocks/forecasts";
import { metricsBlock } from "better-supabase/blocks/metrics";
import { mfaBlock } from "better-supabase/blocks/mfa";
import { notificationsBlock } from "better-supabase/blocks/notifications";
import { numberingBlock } from "better-supabase/blocks/numbering";
import { oauthServerBlock } from "better-supabase/blocks/oauth-server";
import { onboardingBlock } from "better-supabase/blocks/onboarding";
import { ordersBlock } from "better-supabase/blocks/orders";
import { organizationsBlock } from "better-supabase/blocks/organizations";
import { outboxBlock } from "better-supabase/blocks/outbox";
import { contactsBlock } from "better-supabase/blocks/contacts";
import { optionSetsBlock } from "better-supabase/blocks/option-sets";
import { pipelinesBlock } from "better-supabase/blocks/pipelines";
import { profilesBlock } from "better-supabase/blocks/profiles";
import { promotionsBlock } from "better-supabase/blocks/promotions";
import { pushBlock } from "better-supabase/blocks/push";
import { quotesBlock } from "better-supabase/blocks/quotes";
import { rankBlock } from "better-supabase/blocks/rank";
import { reactionsBlock } from "better-supabase/blocks/reactions";
import { relationsBlock } from "better-supabase/blocks/relations";
import { remindersBlock } from "better-supabase/blocks/reminders";
import { automationsBlock } from "better-supabase/blocks/automations";
import { vercelMarketplaceBlock } from "better-supabase/blocks/vercel-marketplace";
import { savedViewsBlock } from "better-supabase/blocks/saved-views";
import { searchBlock } from "better-supabase/blocks/search";
import { serviceAccountsBlock } from "better-supabase/blocks/service-accounts";
import { sessionsBlock } from "better-supabase/blocks/sessions";
import { settingsBlock } from "better-supabase/blocks/settings";
import { shareLinksBlock } from "better-supabase/blocks/share-links";
import { securityEventsBlock } from "better-supabase/blocks/security-events";
import { signingKeysBlock } from "better-supabase/blocks/signing-keys";
import { slaBlock } from "better-supabase/blocks/sla";
import { ssoBlock } from "better-supabase/blocks/sso";
import { stateMachineBlock } from "better-supabase/blocks/state-machine";
import { subjectsBlock } from "better-supabase/blocks/subjects";
import { impersonationBlock } from "better-supabase/blocks/impersonation";
import { partnersBlock } from "better-supabase/blocks/partners";
import { tagsBlock } from "better-supabase/blocks/tags";
import { goalsBlock } from "better-supabase/blocks/goals";
import { teamsBlock } from "better-supabase/blocks/teams";
import { templatesBlock } from "better-supabase/blocks/templates";
import { timeEntriesBlock } from "better-supabase/blocks/time-entries";
import { trashBlock } from "better-supabase/blocks/trash";
import { usageBlock } from "better-supabase/blocks/usage";
import { versionsBlock } from "better-supabase/blocks/versions";
import { waitlistBlock } from "better-supabase/blocks/waitlist";
import { incomingWebhooksBlock } from "better-supabase/blocks/webhooks";
import { webhooksBlock } from "better-supabase/blocks/webhooks";
import { tasksBlock } from "better-supabase/blocks/tasks";
import { workflowEditorBlock } from "better-supabase/blocks/workflow-editor";
import { workflowsBlock } from "better-supabase/blocks/workflows";

import { blockConfig } from "./everything.blocks.generated.ts";

/** The installed blocks, with the settings `better-supabase gen` writes from the config. */
export const blockSet = defineBlocks(blockConfig, {
  projects: projectsBlock,
  permissions: permissionsBlock,
  accessRequests: accessRequestsBlock,
  accounting: accountingBlock,
  agents: agentsBlock,
  aiCache: aiCacheBlock,
  aiChat: aiChatBlock,
  aiEvals: aiEvalsBlock,
  aiFiles: aiFilesBlock,
  aiGuardrails: aiGuardrailsBlock,
  aiKeys: aiKeysBlock,
  aiSchedules: aiSchedulesBlock,
  announcements: announcementsBlock,
  apiKeys: apiKeysBlock,
  approvals: approvalsBlock,
  attachments: attachmentsBlock,
  audit: auditBlock,
  billing: billingBlock,
  bookings: bookingsBlock,
  bulkActions: bulkActionsBlock,
  calendar: calendarBlock,
  carePlans: carePlansBlock,
  catalog: catalogBlock,
  collections: collectionsBlock,
  comments: commentsBlock,
  connectors: connectorsBlock,
  customFields: customFieldsBlock,
  dataLifecycle: dataLifecycleBlock,
  deals: dealsBlock,
  documents: documentsBlock,
  domains: domainsBlock,
  duplicates: duplicatesBlock,
  reviews: reviewsBlock,
  leave: leaveBlock,
  ledger: ledgerBlock,
  assets: assetsBlock,
  scores: scoresBlock,
  moderation: moderationBlock,
  enrollments: enrollmentsBlock,
  guests: guestsBlock,
  passes: passesBlock,
  billableTime: billableTimeBlock,
  leases: leasesBlock,
  ownerStatements: ownerStatementsBlock,
  financing: financingBlock,
  timeRules: timeRulesBlock,
  publicHolidays: publicHolidaysBlock,
  attendance: attendanceBlock,
  sickLeave: sickLeaveBlock,
  projectBudgets: projectBudgetsBlock,
  rentals: rentalsBlock,
  payments: paymentsBlock,
  connections: connectionsBlock,
  customObjects: customObjectsBlock,
  subscriptions: subscriptionsBlock,
  storedValue: storedValueBlock,
  credits: creditsBlock,
  reports: reportsBlock,
  sync: syncBlock,
  fieldAccess: fieldAccessBlock,
  rowScopes: rowScopesBlock,
  expenses: expensesBlock,
  donations: donationsBlock,
  dispatch: dispatchBlock,
  shipments: shipmentsBlock,
  contracts: contractsBlock,
  compliance: complianceBlock,
  acknowledgements: acknowledgementsBlock,
  incidents: incidentsBlock,
  courses: coursesBlock,
  sequences: sequencesBlock,
  leadScoring: leadScoringBlock,
  posts: postsBlock,
  content: contentBlock,
  qualifications: qualificationsBlock,
  risks: risksBlock,
  cases: casesBlock,
  inspections: inspectionsBlock,
  meetings: meetingsBlock,
  maintenance: maintenanceBlock,
  dam: damBlock,
  lims: limsBlock,
  appraisals: appraisalsBlock,
  warehouse: warehouseBlock,
  warranty: warrantyBlock,
  rfqs: rfqsBlock,
  tills: tillsBlock,
  periods: periodsBlock,
  deadlines: deadlinesBlock,
  commissions: commissionsBlock,
  referrals: referralsBlock,
  agentCheckout: agentCheckoutBlock,
  clinicalDecisionSupport: clinicalDecisionSupportBlock,
  ePrescribing: ePrescribingBlock,
  advisories: advisoriesBlock,
  manufacturing: manufacturingBlock,
  banking: bankingBlock,
  legalEntities: legalEntitiesBlock,
  funding: fundingBlock,
  payrollExport: payrollExportBlock,
  tax: taxBlock,
  documentTemplates: documentTemplatesBlock,
  documentLifecycle: documentLifecycleBlock,
  documentLinks: documentLinksBlock,
  printFormats: printFormatsBlock,
  shifts: shiftsBlock,
  consents: consentsBlock,
  observations: observationsBlock,
  medications: medicationsBlock,
  drive: driveBlock,
  employees: employeesBlock,
  activities: activitiesBlock,
  entitlements: entitlementsBlock,
  fieldEncryption: fieldEncryptionBlock,
  flags: flagsBlock,
  forms: formsBlock,
  signatures: signaturesBlock,
  hiring: hiringBlock,
  identities: identitiesBlock,
  imports: importsBlock,
  inbox: inboxBlock,
  inventory: inventoryBlock,
  invoices: invoicesBlock,
  idempotency: idempotencyBlock,
  prompts: promptsBlock,
  queue: queueBlock,
  rateLimit: rateLimitBlock,
  webhookInbox: webhookInboxBlock,
  knowledge: knowledgeBlock,
  memory: memoryBlock,
  messaging: messagingBlock,
  channels: channelsBlock,
  timeline: timelineBlock,
  mailSync: mailSyncBlock,
  segments: segmentsBlock,
  telephony: telephonyBlock,
  campaigns: campaignsBlock,
  assignment: assignmentBlock,
  enrichment: enrichmentBlock,
  fieldHistory: fieldHistoryBlock,
  forecasts: forecastsBlock,
  metrics: metricsBlock,
  mfa: mfaBlock,
  notifications: notificationsBlock,
  numbering: numberingBlock,
  oauthServer: oauthServerBlock,
  onboarding: onboardingBlock,
  orders: ordersBlock,
  organizations: organizationsBlock,
  outbox: outboxBlock,
  contacts: contactsBlock,
  optionSets: optionSetsBlock,
  pipelines: pipelinesBlock,
  profiles: profilesBlock,
  promotions: promotionsBlock,
  push: pushBlock,
  quotes: quotesBlock,
  rank: rankBlock,
  reactions: reactionsBlock,
  relations: relationsBlock,
  reminders: remindersBlock,
  automations: automationsBlock,
  vercelMarketplace: vercelMarketplaceBlock,
  savedViews: savedViewsBlock,
  search: searchBlock,
  serviceAccounts: serviceAccountsBlock,
  sessions: sessionsBlock,
  settings: settingsBlock,
  shareLinks: shareLinksBlock,
  securityEvents: securityEventsBlock,
  signingKeys: signingKeysBlock,
  sla: slaBlock,
  sso: ssoBlock,
  stateMachine: stateMachineBlock,
  subjects: subjectsBlock,
  impersonation: impersonationBlock,
  partners: partnersBlock,
  tags: tagsBlock,
  goals: goalsBlock,
  teams: teamsBlock,
  templates: templatesBlock,
  timeEntries: timeEntriesBlock,
  trash: trashBlock,
  usage: usageBlock,
  versions: versionsBlock,
  waitlist: waitlistBlock,
  incomingWebhooks: incomingWebhooksBlock,
  webhooks: webhooksBlock,
  tasks: tasksBlock,
  workflowEditor: workflowEditorBlock,
  workflows: workflowsBlock,
});

/**
 * The blocks as typed clients, acting as the caller of `supabase`: its
 * token, so RLS and each function's checks apply.
 */
export function blocks(supabase: RpcClient) {
  return blockSet.create({ transport: rpcTransport(supabase) });
}
