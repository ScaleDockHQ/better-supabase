import type { AccessRequestsSqlOptions } from "./access-requests/options.ts";
import type { AccountingSqlOptions } from "./accounting/options.ts";
import type { ActivitiesSqlOptions } from "./activities/options.ts";
import type { AgentsSqlOptions } from "./agents/options.ts";
import type { AiCacheSqlOptions } from "./ai-cache/options.ts";
import type { AiChatSqlOptions } from "./ai-chat/options.ts";
import type { AiEvalsSqlOptions } from "./ai-evals/options.ts";
import type { AiFilesSqlOptions } from "./ai-files/options.ts";
import type { AiGuardrailsSqlOptions } from "./ai-guardrails/options.ts";
import type { AiKeysSqlOptions } from "./ai-keys/options.ts";
import type { AiSchedulesSqlOptions } from "./ai-schedules/options.ts";
import type { AnnouncementsSqlOptions } from "./announcements/options.ts";
import type { ApiKeysSqlOptions } from "./api-keys/options.ts";
import type { ApprovalsSqlOptions } from "./approvals/options.ts";
import type { AssetsSqlOptions } from "./assets/options.ts";
import type { AttachmentsSqlOptions } from "./attachments/options.ts";
import type { AuditSqlOptions } from "./audit/options.ts";
import type { AutomationsSqlOptions } from "./automations/options.ts";
import type { BankingSqlOptions } from "./banking/options.ts";
import type { BillingSqlOptions } from "./billing/options.ts";
import type { BookingsSqlOptions } from "./bookings/options.ts";
import type { BulkActionsSqlOptions } from "./bulk-actions/options.ts";
import type { CalendarSqlOptions } from "./calendar/options.ts";
import type { CampaignsSqlOptions } from "./campaigns/options.ts";
import type { CarePlansSqlOptions } from "./care-plans/options.ts";
import type { CasesSqlOptions } from "./cases/options.ts";
import type { CatalogSqlOptions } from "./catalog/options.ts";
import type { ChatSdkStateSqlOptions } from "./chat-sdk-state/options.ts";
import type { CommentsSqlOptions } from "./comments/options.ts";
import type { CommissionsSqlOptions } from "./commissions/options.ts";
import type { ConnectorsSqlOptions } from "./connectors/options.ts";
import type { ContactsSqlOptions } from "./contacts/options.ts";
import type { ContentSqlOptions } from "./content/options.ts";
import type { ContractsSqlOptions } from "./contracts/options.ts";
import type { CreatedBySqlOptions } from "./created-by/options.ts";
import type { CredentialsSqlOptions } from "./credentials/options.ts";
import type { CreditsSqlOptions } from "./credits/options.ts";
import type { CustomFieldsSqlOptions } from "./custom-fields/options.ts";
import type { CustomObjectsSqlOptions } from "./custom-objects/options.ts";
import type { DataLifecycleSqlOptions } from "./data-lifecycle/options.ts";
import type { DatabasePoliciesSqlOptions } from "./database-policies/options.ts";
import type { DealsSqlOptions } from "./deals/options.ts";
import type { DispatchSqlOptions } from "./dispatch/options.ts";
import type { DocumentTemplatesSqlOptions } from "./document-templates/options.ts";
import type { DocumentsSqlOptions } from "./documents/options.ts";
import type { DomainsSqlOptions } from "./domains/options.ts";
import type { DriveSqlOptions } from "./drive/options.ts";
import type { EmployeesSqlOptions } from "./employees/options.ts";
import type { EnrollmentsSqlOptions } from "./enrollments/options.ts";
import type { ExpensesSqlOptions } from "./expenses/options.ts";
import type { FieldEncryptionSqlOptions } from "./field-encryption/options.ts";
import type { FieldHistorySqlOptions } from "./field-history/options.ts";
import type { FlagsSqlOptions } from "./flags/options.ts";
import type { FormsSqlOptions } from "./forms/options.ts";
import type { FundingSqlOptions } from "./funding/options.ts";
import type { GrantsSqlOptions } from "./grants/options.ts";
import type { GuestsSqlOptions } from "./guests/options.ts";
import type { HiringSqlOptions } from "./hiring/options.ts";
import type { HousekeepingSqlOptions } from "./housekeeping/options.ts";
import type { IdentitiesSqlOptions } from "./identities/options.ts";
import type { ImpersonationSqlOptions } from "./impersonation/options.ts";
import type { ImportsSqlOptions } from "./imports/options.ts";
import type { InboxSqlOptions } from "./inbox/options.ts";
import type { InspectionsSqlOptions } from "./inspections/options.ts";
import type { InventorySqlOptions } from "./inventory/options.ts";
import type { InvoicesSqlOptions } from "./invoices/options.ts";
import type { KnowledgeSqlOptions } from "./knowledge/options.ts";
import type { LeadScoringSqlOptions } from "./lead-scoring/options.ts";
import type { LeasesSqlOptions } from "./leases/options.ts";
import type { LeaveSqlOptions } from "./leave/options.ts";
import type { LegalEntitiesSqlOptions } from "./legal-entities/options.ts";
import type { LimsSqlOptions } from "./lims/options.ts";
import type { MailSyncSqlOptions } from "./mail-sync/options.ts";
import type { MaintenanceSqlOptions } from "./maintenance/options.ts";
import type { ManufacturingSqlOptions } from "./manufacturing/options.ts";
import type { MedicationsSqlOptions } from "./medications/options.ts";
import type { MeetingsSqlOptions } from "./meetings/options.ts";
import type { MembershipsSqlOptions } from "./memberships/options.ts";
import type { MemorySqlOptions } from "./memory/options.ts";
import type { MessagingSqlOptions } from "./messaging/options.ts";
import type { MetricsSqlOptions } from "./metrics/options.ts";
import type { MfaSqlOptions } from "./mfa/options.ts";
import type { ModerationSqlOptions } from "./moderation/options.ts";
import type { NotificationsSqlOptions } from "./notifications/options.ts";
import type { NumberingSqlOptions } from "./numbering/options.ts";
import type { OauthServerSqlOptions } from "./oauth-server/options.ts";
import type { ObservationsSqlOptions } from "./observations/options.ts";
import type { OnboardingSqlOptions } from "./onboarding/options.ts";
import type { OptionSetsSqlOptions } from "./option-sets/options.ts";
import type { BlockOptionsSchema } from "./options.ts";
import type { OrdersSqlOptions } from "./orders/options.ts";
import type {
  OrganizationsSqlOptions,
  InvitationsSqlOptions,
} from "./organizations/options.ts";
import type { OutboxSqlOptions } from "./outbox/options.ts";
import type { PartnersSqlOptions } from "./partners/options.ts";
import type { PassesSqlOptions } from "./passes/options.ts";
import type { PayrollExportSqlOptions } from "./payroll-export/options.ts";
import type { PermissionsSqlOptions } from "./permissions/options.ts";
import type { PipelinesSqlOptions } from "./pipelines/options.ts";
import type { PostsSqlOptions } from "./posts/options.ts";
import type { ProfilesSqlOptions } from "./profiles/options.ts";
import type { ProjectsSqlOptions } from "./projects/options.ts";
import type { PromotionsSqlOptions } from "./promotions/options.ts";
import type { PromptsSqlOptions } from "./prompts/options.ts";
import type { QualificationsSqlOptions } from "./qualifications/options.ts";
import type { QueueSqlOptions, RateLimitSqlOptions } from "./queue/options.ts";
import type { QuotesSqlOptions } from "./quotes/options.ts";
import type { ReactionsSqlOptions } from "./reactions/options.ts";
import type { ReferralsSqlOptions } from "./referrals/options.ts";
import type { RelationsSqlOptions } from "./relations/options.ts";
import type { RemindersSqlOptions } from "./reminders/options.ts";
import type { RentalsSqlOptions } from "./rentals/options.ts";
import type { ReportsSqlOptions } from "./reports/options.ts";
import type { ReservedSlugsSqlOptions } from "./reserved-slugs/options.ts";
import type { ReviewsSqlOptions } from "./reviews/options.ts";
import type { RisksSqlOptions } from "./risks/options.ts";
import type { ScoresSqlOptions } from "./scores/options.ts";
import type { SearchSqlOptions } from "./search/options.ts";
import type { SecurityEventsSqlOptions } from "./security-events/options.ts";
import type { SegmentsSqlOptions } from "./segments/options.ts";
import type { SequencesSqlOptions } from "./sequences/options.ts";
import type { SessionsSqlOptions } from "./sessions/options.ts";
import type { SettingsSqlOptions } from "./settings/options.ts";
import type { ShareLinksSqlOptions } from "./share-links/options.ts";
import type { ShiftsSqlOptions } from "./shifts/options.ts";
import type { SignaturesSqlOptions } from "./signatures/options.ts";
import type { SigningKeysSqlOptions } from "./signing-keys/options.ts";
import type { SlaSqlOptions } from "./sla/options.ts";
import type { SsoSqlOptions } from "./sso/options.ts";
import type { StateMachineSqlOptions } from "./state-machine/options.ts";
import type { StoredValueSqlOptions } from "./stored-value/options.ts";
import type { StreamsSqlOptions } from "./streams/options.ts";
import type { SubjectsSqlOptions } from "./subjects/options.ts";
import type { SubscriptionsSqlOptions } from "./subscriptions/options.ts";
import type { SyncSqlOptions } from "./sync/options.ts";
import type { TagsSqlOptions } from "./tags/options.ts";
import type { TasksSqlOptions } from "./tasks/options.ts";
import type { TeamsSqlOptions } from "./teams/options.ts";
import type { TelephonySqlOptions } from "./telephony/options.ts";
import type { TemplatesSqlOptions } from "./templates/options.ts";
import type { TimeEntriesSqlOptions } from "./time-entries/options.ts";
import type { TrashSqlOptions } from "./trash/options.ts";
import type { UpdatedAtSqlOptions } from "./updated-at/options.ts";
import type { UsageSqlOptions } from "./usage/options.ts";
import type { VectorSearchSqlOptions } from "./vector-search/options.ts";
import type { VercelMarketplaceSqlOptions } from "./vercel-marketplace/options.ts";
import type { VersionsSqlOptions } from "./versions/options.ts";
import type { WaitlistSqlOptions } from "./waitlist/options.ts";
import type {
  WebhooksSqlOptions,
  IncomingWebhooksSqlOptions,
} from "./webhooks/options.ts";
import type { WorkflowSdkSqlOptions } from "./workflow-sdk/options.ts";

import { accessRequestsSqlOptions } from "./access-requests/options.ts";
import { accountingSqlOptions } from "./accounting/options.ts";
import { activitiesSqlOptions } from "./activities/options.ts";
import { agentsSqlOptions } from "./agents/options.ts";
import { aiCacheSqlOptions } from "./ai-cache/options.ts";
import { aiChatSqlOptions } from "./ai-chat/options.ts";
import { aiEvalsSqlOptions } from "./ai-evals/options.ts";
import { aiFilesSqlOptions } from "./ai-files/options.ts";
import { aiGuardrailsSqlOptions } from "./ai-guardrails/options.ts";
import { aiKeysSqlOptions } from "./ai-keys/options.ts";
import { aiSchedulesSqlOptions } from "./ai-schedules/options.ts";
import { announcementsSqlOptions } from "./announcements/options.ts";
import { apiKeysSqlOptions } from "./api-keys/options.ts";
import { approvalsSqlOptions } from "./approvals/options.ts";
import { assetsSqlOptions } from "./assets/options.ts";
import { attachmentsSqlOptions } from "./attachments/options.ts";
import { auditSqlOptions } from "./audit/options.ts";
import { automationsSqlOptions } from "./automations/options.ts";
import { bankingSqlOptions } from "./banking/options.ts";
import { billingSqlOptions } from "./billing/options.ts";
import { bookingsSqlOptions } from "./bookings/options.ts";
import { bulkActionsSqlOptions } from "./bulk-actions/options.ts";
import { calendarSqlOptions } from "./calendar/options.ts";
import { campaignsSqlOptions } from "./campaigns/options.ts";
import { carePlansSqlOptions } from "./care-plans/options.ts";
import { casesSqlOptions } from "./cases/options.ts";
import { catalogSqlOptions } from "./catalog/options.ts";
import { chatSdkStateSqlOptions } from "./chat-sdk-state/options.ts";
import { commentsSqlOptions } from "./comments/options.ts";
import { commissionsSqlOptions } from "./commissions/options.ts";
import { connectorsSqlOptions } from "./connectors/options.ts";
import { contactsSqlOptions } from "./contacts/options.ts";
import { contentSqlOptions } from "./content/options.ts";
import { contractsSqlOptions } from "./contracts/options.ts";
import { createdBySqlOptions } from "./created-by/options.ts";
import { credentialsSqlOptions } from "./credentials/options.ts";
import { creditsSqlOptions } from "./credits/options.ts";
import { customFieldsSqlOptions } from "./custom-fields/options.ts";
import { customObjectsSqlOptions } from "./custom-objects/options.ts";
import { dataLifecycleSqlOptions } from "./data-lifecycle/options.ts";
import { databasePoliciesSqlOptions } from "./database-policies/options.ts";
import { dealsSqlOptions } from "./deals/options.ts";
import { dispatchSqlOptions } from "./dispatch/options.ts";
import { documentTemplatesSqlOptions } from "./document-templates/options.ts";
import { documentsSqlOptions } from "./documents/options.ts";
import { domainsSqlOptions } from "./domains/options.ts";
import { driveSqlOptions } from "./drive/options.ts";
import { employeesSqlOptions } from "./employees/options.ts";
import { enrollmentsSqlOptions } from "./enrollments/options.ts";
import { expensesSqlOptions } from "./expenses/options.ts";
import { fieldEncryptionSqlOptions } from "./field-encryption/options.ts";
import { fieldHistorySqlOptions } from "./field-history/options.ts";
import { flagsSqlOptions } from "./flags/options.ts";
import { formsSqlOptions } from "./forms/options.ts";
import { fundingSqlOptions } from "./funding/options.ts";
import { grantsSqlOptions } from "./grants/options.ts";
import { guestsSqlOptions } from "./guests/options.ts";
import { hiringSqlOptions } from "./hiring/options.ts";
import { housekeepingSqlOptions } from "./housekeeping/options.ts";
import { identitiesSqlOptions } from "./identities/options.ts";
import { impersonationSqlOptions } from "./impersonation/options.ts";
import { importsSqlOptions } from "./imports/options.ts";
import { inboxSqlOptions } from "./inbox/options.ts";
import { inspectionsSqlOptions } from "./inspections/options.ts";
import { inventorySqlOptions } from "./inventory/options.ts";
import { invoicesSqlOptions } from "./invoices/options.ts";
import { knowledgeSqlOptions } from "./knowledge/options.ts";
import { leadScoringSqlOptions } from "./lead-scoring/options.ts";
import { leasesSqlOptions } from "./leases/options.ts";
import { leaveSqlOptions } from "./leave/options.ts";
import { legalEntitiesSqlOptions } from "./legal-entities/options.ts";
import { limsSqlOptions } from "./lims/options.ts";
import { mailSyncSqlOptions } from "./mail-sync/options.ts";
import { maintenanceSqlOptions } from "./maintenance/options.ts";
import { manufacturingSqlOptions } from "./manufacturing/options.ts";
import { medicationsSqlOptions } from "./medications/options.ts";
import { meetingsSqlOptions } from "./meetings/options.ts";
import { membershipsSqlOptions } from "./memberships/options.ts";
import { memorySqlOptions } from "./memory/options.ts";
import { messagingSqlOptions } from "./messaging/options.ts";
import { metricsSqlOptions } from "./metrics/options.ts";
import { mfaSqlOptions } from "./mfa/options.ts";
import { moderationSqlOptions } from "./moderation/options.ts";
import { notificationsSqlOptions } from "./notifications/options.ts";
import { numberingSqlOptions } from "./numbering/options.ts";
import { oauthServerSqlOptions } from "./oauth-server/options.ts";
import { observationsSqlOptions } from "./observations/options.ts";
import { onboardingSqlOptions } from "./onboarding/options.ts";
import { optionSetsSqlOptions } from "./option-sets/options.ts";
import { NO_OPTIONS } from "./options.ts";
import { ordersSqlOptions } from "./orders/options.ts";
import {
  organizationsSqlOptions,
  invitationsSqlOptions,
} from "./organizations/options.ts";
import { outboxSqlOptions } from "./outbox/options.ts";
import { partnersSqlOptions } from "./partners/options.ts";
import { passesSqlOptions } from "./passes/options.ts";
import { payrollExportSqlOptions } from "./payroll-export/options.ts";
import { permissionsSqlOptions } from "./permissions/options.ts";
import { pipelinesSqlOptions } from "./pipelines/options.ts";
import { postsSqlOptions } from "./posts/options.ts";
import { profilesSqlOptions } from "./profiles/options.ts";
import { projectsSqlOptions } from "./projects/options.ts";
import { promotionsSqlOptions } from "./promotions/options.ts";
import { promptsSqlOptions } from "./prompts/options.ts";
import { qualificationsSqlOptions } from "./qualifications/options.ts";
import { queueSqlOptions, rateLimitSqlOptions } from "./queue/options.ts";
import { quotesSqlOptions } from "./quotes/options.ts";
import { reactionsSqlOptions } from "./reactions/options.ts";
import { referralsSqlOptions } from "./referrals/options.ts";
import { relationsSqlOptions } from "./relations/options.ts";
import { remindersSqlOptions } from "./reminders/options.ts";
import { rentalsSqlOptions } from "./rentals/options.ts";
import { reportsSqlOptions } from "./reports/options.ts";
import { reservedSlugsSqlOptions } from "./reserved-slugs/options.ts";
import { reviewsSqlOptions } from "./reviews/options.ts";
import { risksSqlOptions } from "./risks/options.ts";
import { scoresSqlOptions } from "./scores/options.ts";
import { searchSqlOptions } from "./search/options.ts";
import { securityEventsSqlOptions } from "./security-events/options.ts";
import { segmentsSqlOptions } from "./segments/options.ts";
import { sequencesSqlOptions } from "./sequences/options.ts";
import { sessionsSqlOptions } from "./sessions/options.ts";
import { settingsSqlOptions } from "./settings/options.ts";
import { shareLinksSqlOptions } from "./share-links/options.ts";
import { shiftsSqlOptions } from "./shifts/options.ts";
import { signaturesSqlOptions } from "./signatures/options.ts";
import { signingKeysSqlOptions } from "./signing-keys/options.ts";
import { slaSqlOptions } from "./sla/options.ts";
import { ssoSqlOptions } from "./sso/options.ts";
import { stateMachineSqlOptions } from "./state-machine/options.ts";
import { storedValueSqlOptions } from "./stored-value/options.ts";
import { streamsSqlOptions } from "./streams/options.ts";
import { subjectsSqlOptions } from "./subjects/options.ts";
import { subscriptionsSqlOptions } from "./subscriptions/options.ts";
import { syncSqlOptions } from "./sync/options.ts";
import { tagsSqlOptions } from "./tags/options.ts";
import { tasksSqlOptions } from "./tasks/options.ts";
import { teamsSqlOptions } from "./teams/options.ts";
import { telephonySqlOptions } from "./telephony/options.ts";
import { templatesSqlOptions } from "./templates/options.ts";
import { timeEntriesSqlOptions } from "./time-entries/options.ts";
import { trashSqlOptions } from "./trash/options.ts";
import { updatedAtSqlOptions } from "./updated-at/options.ts";
import { usageSqlOptions } from "./usage/options.ts";
import { vectorSearchSqlOptions } from "./vector-search/options.ts";
import { vercelMarketplaceSqlOptions } from "./vercel-marketplace/options.ts";
import { versionsSqlOptions } from "./versions/options.ts";
import { waitlistSqlOptions } from "./waitlist/options.ts";
import {
  webhooksSqlOptions,
  incomingWebhooksSqlOptions,
} from "./webhooks/options.ts";
import { workflowSdkSqlOptions } from "./workflow-sdk/options.ts";

type None = Record<never, never>;

/**
 * The options of every SQL module, keyed by module name. `BlocksConfig` types
 * `blocks.<module>.options` from it, and `schemas/config.json` is generated
 * from `BLOCK_OPTION_SCHEMAS`.
 */
export interface BlockOptionsRegistry {
  readonly "access-requests": AccessRequestsSqlOptions;
  readonly accounting: AccountingSqlOptions;
  readonly acknowledgements: None;
  readonly activities: ActivitiesSqlOptions;
  readonly agents: AgentsSqlOptions;
  readonly "ai-cache": AiCacheSqlOptions;
  readonly prompts: PromptsSqlOptions;
  readonly "ai-chat": AiChatSqlOptions;
  readonly "ai-evals": AiEvalsSqlOptions;
  readonly "ai-files": AiFilesSqlOptions;
  readonly "ai-guardrails": AiGuardrailsSqlOptions;
  readonly "ai-keys": AiKeysSqlOptions;
  readonly "ai-schedules": AiSchedulesSqlOptions;
  readonly announcements: AnnouncementsSqlOptions;
  readonly "api-keys": ApiKeysSqlOptions;
  readonly approvals: ApprovalsSqlOptions;
  readonly assets: AssetsSqlOptions;
  readonly assignment: None;
  readonly attachments: AttachmentsSqlOptions;
  readonly audit: AuditSqlOptions;
  readonly automations: AutomationsSqlOptions;
  readonly banking: BankingSqlOptions;
  readonly tax: Record<never, never>;
  readonly "document-templates": DocumentTemplatesSqlOptions;
  readonly payments: None;
  readonly "database-signature": None;
  readonly "document-lifecycle": None;
  readonly "document-links": None;
  readonly "print-formats": None;
  readonly "payroll-export": PayrollExportSqlOptions;
  readonly "billable-time": None;
  readonly billing: BillingSqlOptions;
  readonly bookings: BookingsSqlOptions;
  readonly "bulk-actions": BulkActionsSqlOptions;
  readonly calendar: CalendarSqlOptions;
  readonly "care-plans": CarePlansSqlOptions;
  readonly catalog: CatalogSqlOptions;
  readonly channels: None;
  readonly "chat-sdk-state": ChatSdkStateSqlOptions;
  readonly collections: None;
  readonly comments: CommentsSqlOptions;
  readonly commissions: CommissionsSqlOptions;
  readonly compliance: None;
  readonly connections: None;
  readonly connectors: ConnectorsSqlOptions;
  readonly consents: None;
  readonly contacts: ContactsSqlOptions;
  readonly contracts: ContractsSqlOptions;
  readonly courses: None;
  readonly "created-by": CreatedBySqlOptions;
  readonly credentials: CredentialsSqlOptions;
  readonly "custom-fields": CustomFieldsSqlOptions;
  readonly "custom-objects": CustomObjectsSqlOptions;
  readonly flags: FlagsSqlOptions;
  readonly "data-lifecycle": DataLifecycleSqlOptions;
  readonly "database-policies": DatabasePoliciesSqlOptions;
  readonly deals: DealsSqlOptions;
  readonly dispatch: DispatchSqlOptions;
  readonly documents: DocumentsSqlOptions;
  readonly domains: DomainsSqlOptions;
  readonly duplicates: Record<never, never>;
  readonly donations: None;
  readonly drive: DriveSqlOptions;
  readonly "drive-files": None;
  readonly employees: EmployeesSqlOptions;
  readonly enrichment: None;
  readonly enrollments: EnrollmentsSqlOptions;
  readonly entitlements: None;
  readonly expenses: ExpensesSqlOptions;
  readonly "field-encryption": FieldEncryptionSqlOptions;
  readonly "field-access": None;
  readonly "field-history": FieldHistorySqlOptions;
  readonly financing: None;
  readonly "time-rules": None;
  readonly "public-holidays": None;
  readonly attendance: None;
  readonly "sick-leave": None;
  readonly "project-budgets": None;
  readonly forecasts: None;
  readonly forms: FormsSqlOptions;
  readonly goals: None;
  readonly grants: GrantsSqlOptions;
  readonly guests: GuestsSqlOptions;
  readonly hiring: HiringSqlOptions;
  readonly housekeeping: HousekeepingSqlOptions;
  readonly seeds: None;
  readonly idempotency: None;
  readonly identities: IdentitiesSqlOptions;
  readonly impersonation: ImpersonationSqlOptions;
  readonly partners: PartnersSqlOptions;
  readonly imports: ImportsSqlOptions;
  readonly inbox: InboxSqlOptions;
  readonly incidents: None;
  readonly inspections: InspectionsSqlOptions;
  readonly meetings: MeetingsSqlOptions;
  readonly maintenance: MaintenanceSqlOptions;
  readonly dam: Record<never, never>;
  readonly lims: LimsSqlOptions;
  readonly appraisals: Record<never, never>;
  readonly warehouse: Record<never, never>;
  readonly warranty: Record<never, never>;
  readonly rfqs: Record<never, never>;
  readonly tills: Record<never, never>;
  readonly periods: Record<never, never>;
  readonly deadlines: Record<never, never>;
  readonly "agent-checkout": Record<never, never>;
  readonly "clinical-decision-support": Record<never, never>;
  readonly "e-prescribing": Record<never, never>;
  readonly advisories: Record<never, never>;
  readonly inventory: InventorySqlOptions;
  readonly invitations: InvitationsSqlOptions;
  readonly invoices: InvoicesSqlOptions;
  readonly "jsonb-schemas": None;
  readonly knowledge: KnowledgeSqlOptions;
  readonly "lead-scoring": LeadScoringSqlOptions;
  readonly leases: LeasesSqlOptions;
  readonly rentals: RentalsSqlOptions;
  readonly subscriptions: SubscriptionsSqlOptions;
  readonly "stored-value": StoredValueSqlOptions;
  readonly credits: CreditsSqlOptions;
  readonly reports: ReportsSqlOptions;
  readonly "row-scopes": None;
  readonly leave: LeaveSqlOptions;
  readonly ledger: None;
  readonly "legal-entities": LegalEntitiesSqlOptions;
  readonly "mail-sync": MailSyncSqlOptions;
  readonly manufacturing: ManufacturingSqlOptions;
  readonly funding: FundingSqlOptions;
  readonly memberships: MembershipsSqlOptions;
  readonly memory: MemorySqlOptions;
  readonly messaging: MessagingSqlOptions;
  readonly metrics: MetricsSqlOptions;
  readonly mfa: MfaSqlOptions;
  readonly moderation: ModerationSqlOptions;
  readonly notifications: NotificationsSqlOptions;
  readonly numbering: NumberingSqlOptions;
  readonly "oauth-server": OauthServerSqlOptions;
  readonly onboarding: OnboardingSqlOptions;
  readonly orders: OrdersSqlOptions;
  readonly organizations: OrganizationsSqlOptions;
  readonly outbox: OutboxSqlOptions;
  readonly "owner-statements": None;
  readonly passes: PassesSqlOptions;
  readonly permissions: PermissionsSqlOptions;
  readonly pgtap: None;
  readonly "option-sets": OptionSetsSqlOptions;
  readonly pipelines: PipelinesSqlOptions;
  readonly projects: ProjectsSqlOptions;
  readonly posts: PostsSqlOptions;
  readonly content: ContentSqlOptions;
  readonly qualifications: QualificationsSqlOptions;
  readonly shifts: ShiftsSqlOptions;
  readonly medications: MedicationsSqlOptions;
  readonly profiles: ProfilesSqlOptions;
  readonly promotions: PromotionsSqlOptions;
  readonly push: None;
  readonly queue: QueueSqlOptions;
  readonly quotes: QuotesSqlOptions;
  readonly rank: None;
  readonly "rate-limit": RateLimitSqlOptions;
  readonly reactions: ReactionsSqlOptions;
  readonly "read-sets": None;
  readonly recurrence: None;
  readonly "realtime-tables": None;
  readonly "record-shares": None;
  readonly referrals: ReferralsSqlOptions;
  readonly relations: RelationsSqlOptions;
  readonly reminders: RemindersSqlOptions;
  readonly "reserved-slugs": ReservedSlugsSqlOptions;
  readonly reviews: ReviewsSqlOptions;
  readonly risks: RisksSqlOptions;
  readonly cases: CasesSqlOptions;
  readonly observations: ObservationsSqlOptions;
  readonly "rls-guard": None;
  readonly "saved-views": None;
  readonly scores: ScoresSqlOptions;
  readonly search: SearchSqlOptions;
  readonly "security-events": SecurityEventsSqlOptions;
  readonly segments: SegmentsSqlOptions;
  readonly telephony: TelephonySqlOptions;
  readonly campaigns: CampaignsSqlOptions;
  readonly sequences: SequencesSqlOptions;
  readonly "service-accounts": None;
  readonly sessions: SessionsSqlOptions;
  readonly settings: SettingsSqlOptions;
  readonly "share-links": ShareLinksSqlOptions;
  readonly shipments: None;
  readonly signatures: SignaturesSqlOptions;
  readonly "signing-keys": SigningKeysSqlOptions;
  readonly sla: SlaSqlOptions;
  readonly sso: SsoSqlOptions;
  readonly "state-machine": StateMachineSqlOptions;
  readonly streams: StreamsSqlOptions;
  readonly subjects: SubjectsSqlOptions;
  readonly sync: SyncSqlOptions;
  readonly tags: TagsSqlOptions;
  readonly tasks: TasksSqlOptions;
  readonly teams: TeamsSqlOptions;
  readonly templates: TemplatesSqlOptions;
  readonly "time-entries": TimeEntriesSqlOptions;
  readonly timeline: None;
  readonly trash: TrashSqlOptions;
  readonly "updated-at": UpdatedAtSqlOptions;
  readonly usage: UsageSqlOptions;
  readonly "vector-search": VectorSearchSqlOptions;
  readonly "vercel-marketplace": VercelMarketplaceSqlOptions;
  readonly versions: VersionsSqlOptions;
  readonly waitlist: WaitlistSqlOptions;
  readonly "webhook-inbox": None;
  readonly "incoming-webhooks": IncomingWebhooksSqlOptions;
  readonly webhooks: WebhooksSqlOptions;
  readonly "workflow-editor": None;
  readonly "workflow-sdk": WorkflowSdkSqlOptions;
  readonly workflows: None;
}

/** The options schema of every SQL module, keyed by module name. */
export const BLOCK_OPTION_SCHEMAS: {
  readonly [M in keyof BlockOptionsRegistry]: BlockOptionsSchema<
    BlockOptionsRegistry[M]
  >;
} = {
  "access-requests": accessRequestsSqlOptions,
  accounting: accountingSqlOptions,
  activities: activitiesSqlOptions,
  agents: agentsSqlOptions,
  "ai-cache": aiCacheSqlOptions,
  prompts: promptsSqlOptions,
  "ai-chat": aiChatSqlOptions,
  "ai-evals": aiEvalsSqlOptions,
  "ai-files": aiFilesSqlOptions,
  "ai-guardrails": aiGuardrailsSqlOptions,
  "ai-keys": aiKeysSqlOptions,
  "ai-schedules": aiSchedulesSqlOptions,
  announcements: announcementsSqlOptions,
  acknowledgements: NO_OPTIONS,
  "api-keys": apiKeysSqlOptions,
  approvals: approvalsSqlOptions,
  assets: assetsSqlOptions,
  manufacturing: manufacturingSqlOptions,
  funding: fundingSqlOptions,
  passes: passesSqlOptions,
  assignment: NO_OPTIONS,
  attachments: attachmentsSqlOptions,
  audit: auditSqlOptions,
  automations: automationsSqlOptions,
  banking: bankingSqlOptions,
  tax: NO_OPTIONS,
  "document-templates": documentTemplatesSqlOptions,
  payments: NO_OPTIONS,
  "database-signature": NO_OPTIONS,
  "document-lifecycle": NO_OPTIONS,
  "document-links": NO_OPTIONS,
  "print-formats": NO_OPTIONS,
  "payroll-export": payrollExportSqlOptions,
  "billable-time": NO_OPTIONS,
  billing: billingSqlOptions,
  bookings: bookingsSqlOptions,
  "bulk-actions": bulkActionsSqlOptions,
  calendar: calendarSqlOptions,
  "care-plans": carePlansSqlOptions,
  catalog: catalogSqlOptions,
  channels: NO_OPTIONS,
  "chat-sdk-state": chatSdkStateSqlOptions,
  collections: NO_OPTIONS,
  comments: commentsSqlOptions,
  commissions: commissionsSqlOptions,
  compliance: NO_OPTIONS,
  connections: NO_OPTIONS,
  connectors: connectorsSqlOptions,
  consents: NO_OPTIONS,
  contacts: contactsSqlOptions,
  contracts: contractsSqlOptions,
  courses: NO_OPTIONS,
  "created-by": createdBySqlOptions,
  credentials: credentialsSqlOptions,
  "custom-fields": customFieldsSqlOptions,
  "custom-objects": customObjectsSqlOptions,
  "data-lifecycle": dataLifecycleSqlOptions,
  "database-policies": databasePoliciesSqlOptions,
  deals: dealsSqlOptions,
  dispatch: dispatchSqlOptions,
  documents: documentsSqlOptions,
  domains: domainsSqlOptions,
  duplicates: NO_OPTIONS,
  donations: NO_OPTIONS,
  drive: driveSqlOptions,
  grants: grantsSqlOptions,
  "drive-files": NO_OPTIONS,
  employees: employeesSqlOptions,
  enrichment: NO_OPTIONS,
  enrollments: enrollmentsSqlOptions,
  entitlements: NO_OPTIONS,
  expenses: expensesSqlOptions,
  flags: flagsSqlOptions,
  "field-encryption": fieldEncryptionSqlOptions,
  "field-access": NO_OPTIONS,
  "field-history": fieldHistorySqlOptions,
  financing: NO_OPTIONS,
  "time-rules": NO_OPTIONS,
  "public-holidays": NO_OPTIONS,
  attendance: NO_OPTIONS,
  "sick-leave": NO_OPTIONS,
  "project-budgets": NO_OPTIONS,
  forecasts: NO_OPTIONS,
  forms: formsSqlOptions,
  goals: NO_OPTIONS,
  guests: guestsSqlOptions,
  hiring: hiringSqlOptions,
  housekeeping: housekeepingSqlOptions,
  seeds: NO_OPTIONS,
  idempotency: NO_OPTIONS,
  impersonation: impersonationSqlOptions,
  partners: partnersSqlOptions,
  imports: importsSqlOptions,
  inbox: inboxSqlOptions,
  incidents: NO_OPTIONS,
  inspections: inspectionsSqlOptions,
  meetings: meetingsSqlOptions,
  inventory: inventorySqlOptions,
  invitations: invitationsSqlOptions,
  invoices: invoicesSqlOptions,
  "jsonb-schemas": NO_OPTIONS,
  knowledge: knowledgeSqlOptions,
  "lead-scoring": leadScoringSqlOptions,
  leases: leasesSqlOptions,
  rentals: rentalsSqlOptions,
  subscriptions: subscriptionsSqlOptions,
  "stored-value": storedValueSqlOptions,
  credits: creditsSqlOptions,
  reports: reportsSqlOptions,
  "row-scopes": NO_OPTIONS,
  leave: leaveSqlOptions,
  ledger: NO_OPTIONS,
  identities: identitiesSqlOptions,
  "legal-entities": legalEntitiesSqlOptions,
  "mail-sync": mailSyncSqlOptions,
  maintenance: maintenanceSqlOptions,
  dam: NO_OPTIONS,
  lims: limsSqlOptions,
  appraisals: NO_OPTIONS,
  warehouse: NO_OPTIONS,
  warranty: NO_OPTIONS,
  rfqs: NO_OPTIONS,
  tills: NO_OPTIONS,
  periods: NO_OPTIONS,
  deadlines: NO_OPTIONS,
  "agent-checkout": NO_OPTIONS,
  "clinical-decision-support": NO_OPTIONS,
  "e-prescribing": NO_OPTIONS,
  advisories: NO_OPTIONS,
  memberships: membershipsSqlOptions,
  memory: memorySqlOptions,
  messaging: messagingSqlOptions,
  metrics: metricsSqlOptions,
  mfa: mfaSqlOptions,
  moderation: moderationSqlOptions,
  notifications: notificationsSqlOptions,
  numbering: numberingSqlOptions,
  "oauth-server": oauthServerSqlOptions,
  onboarding: onboardingSqlOptions,
  orders: ordersSqlOptions,
  organizations: organizationsSqlOptions,
  outbox: outboxSqlOptions,
  "owner-statements": NO_OPTIONS,
  permissions: permissionsSqlOptions,
  pgtap: NO_OPTIONS,
  "option-sets": optionSetsSqlOptions,
  pipelines: pipelinesSqlOptions,
  projects: projectsSqlOptions,
  posts: postsSqlOptions,
  content: contentSqlOptions,
  qualifications: qualificationsSqlOptions,
  shifts: shiftsSqlOptions,
  medications: medicationsSqlOptions,
  profiles: profilesSqlOptions,
  promotions: promotionsSqlOptions,
  push: NO_OPTIONS,
  queue: queueSqlOptions,
  quotes: quotesSqlOptions,
  rank: NO_OPTIONS,
  "rate-limit": rateLimitSqlOptions,
  reactions: reactionsSqlOptions,
  "read-sets": NO_OPTIONS,
  recurrence: NO_OPTIONS,
  "realtime-tables": NO_OPTIONS,
  "record-shares": NO_OPTIONS,
  referrals: referralsSqlOptions,
  relations: relationsSqlOptions,
  reminders: remindersSqlOptions,
  "reserved-slugs": reservedSlugsSqlOptions,
  reviews: reviewsSqlOptions,
  risks: risksSqlOptions,
  cases: casesSqlOptions,
  observations: observationsSqlOptions,
  "rls-guard": NO_OPTIONS,
  "saved-views": NO_OPTIONS,
  scores: scoresSqlOptions,
  search: searchSqlOptions,
  "security-events": securityEventsSqlOptions,
  segments: segmentsSqlOptions,
  telephony: telephonySqlOptions,
  campaigns: campaignsSqlOptions,
  sequences: sequencesSqlOptions,
  "service-accounts": NO_OPTIONS,
  sessions: sessionsSqlOptions,
  settings: settingsSqlOptions,
  "share-links": shareLinksSqlOptions,
  shipments: NO_OPTIONS,
  signatures: signaturesSqlOptions,
  "signing-keys": signingKeysSqlOptions,
  sla: slaSqlOptions,
  sso: ssoSqlOptions,
  "state-machine": stateMachineSqlOptions,
  streams: streamsSqlOptions,
  subjects: subjectsSqlOptions,
  sync: syncSqlOptions,
  tags: tagsSqlOptions,
  tasks: tasksSqlOptions,
  teams: teamsSqlOptions,
  templates: templatesSqlOptions,
  "time-entries": timeEntriesSqlOptions,
  timeline: NO_OPTIONS,
  trash: trashSqlOptions,
  "updated-at": updatedAtSqlOptions,
  usage: usageSqlOptions,
  "vector-search": vectorSearchSqlOptions,
  "vercel-marketplace": vercelMarketplaceSqlOptions,
  versions: versionsSqlOptions,
  waitlist: waitlistSqlOptions,
  "webhook-inbox": NO_OPTIONS,
  "incoming-webhooks": incomingWebhooksSqlOptions,
  webhooks: webhooksSqlOptions,
  "workflow-editor": NO_OPTIONS,
  "workflow-sdk": workflowSdkSqlOptions,
  workflows: NO_OPTIONS,
};

/** The manifest's options schema of `module`, when it is a built-in module. */
export function optionSchemaOf(module: string): BlockOptionsSchema | undefined {
  return Object.entries(BLOCK_OPTION_SCHEMAS).find(
    ([name]) => name === module,
  )?.[1];
}
