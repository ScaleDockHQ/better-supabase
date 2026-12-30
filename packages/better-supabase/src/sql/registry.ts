import type { AnyBlocksConfig, BlockScope } from "../config/blocks.ts";
import type {
  BlockSqlDefinition,
  BlockSqlLayout,
  BlockSql,
} from "./module-types.ts";

import { BLOCK_SCOPES } from "../config/blocks.ts";
import { PRESET_CATALOG } from "../preset/catalog.generated.ts";
import { applyActorWriteGuards } from "./actor-guard.ts";
import { DECLARED_BLOCK_SQL_MODULES } from "./block-registry.generated.ts";
import {
  checkMachine,
  declaredMachines,
  bodyWithMachines,
} from "./machines.ts";
import { migrationOptionUses } from "./migration-options.ts";
import { bindModuleRegistry, moduleContext } from "./module-context.ts";
import { ACCESS_REQUESTS } from "./modules/access-requests.ts";
import { ACCOUNTING } from "./modules/accounting.ts";
import { ACKNOWLEDGEMENTS } from "./modules/acknowledgements.ts";
import { ACTIVITIES } from "./modules/activities.ts";
import { ADVISORIES } from "./modules/advisories.ts";
import { AGENT_CHECKOUT } from "./modules/agent-checkout.ts";
import { AGENTS_MODULE } from "./modules/agents.ts";
import { AI_CACHE } from "./modules/ai-cache.ts";
import { AI_CHAT } from "./modules/ai-chat.ts";
import { AI_EVALS } from "./modules/ai-evals.ts";
import { AI_FILES } from "./modules/ai-files.ts";
import { AI_GUARDRAILS } from "./modules/ai-guardrails.ts";
import { AI_PROVIDERS } from "./modules/ai-keys.ts";
import { AI_TASKS } from "./modules/ai-schedules.ts";
import { ANNOUNCEMENTS } from "./modules/announcements.ts";
import { API_KEYS } from "./modules/api-keys.ts";
import { APPRAISALS } from "./modules/appraisals.ts";
import { APPROVALS } from "./modules/approvals.ts";
import { ASSETS } from "./modules/assets.ts";
import { ASSIGNMENT } from "./modules/assignment.ts";
import { ATTACHMENTS } from "./modules/attachments.ts";
import { ATTENDANCE } from "./modules/attendance.ts";
import { AUDIT } from "./modules/audit.ts";
import { RULES } from "./modules/automations.ts";
import { BANKING } from "./modules/banking.ts";
import { BILLABLE_TIME } from "./modules/billable-time.ts";
import { BILLING } from "./modules/billing.ts";
import { BOOKINGS } from "./modules/bookings.ts";
import { BULK } from "./modules/bulk-actions.ts";
import { CALENDAR } from "./modules/calendar.ts";
import { CAMPAIGNS } from "./modules/campaigns.ts";
import { CARE_PLANS } from "./modules/care-plans.ts";
import { CASES } from "./modules/cases.ts";
import { CATALOG } from "./modules/catalog.ts";
import { CHANNELS } from "./modules/channels.ts";
import { CHAT_SDK_STATE } from "./modules/chat-sdk-state.ts";
import { CLINICAL_DECISION_SUPPORT } from "./modules/clinical-decision-support.ts";
import { COLLECTIONS } from "./modules/collections.ts";
import { COMMENTS } from "./modules/comments.ts";
import { COMMISSIONS } from "./modules/commissions.ts";
import { COMPLIANCE } from "./modules/compliance.ts";
import { CONNECTIONS } from "./modules/connections.ts";
import { CONNECTORS } from "./modules/connectors.ts";
import { CONSENTS } from "./modules/consents.ts";
import { PARTIES } from "./modules/contacts.ts";
import { CONTENT } from "./modules/content.ts";
import { CONTRACTS } from "./modules/contracts.ts";
import { COURSES } from "./modules/courses.ts";
import { ACTOR } from "./modules/created-by.ts";
import { CREDENTIALS } from "./modules/credentials.ts";
import { CREDITS } from "./modules/credits.ts";
import { CUSTOM_FIELDS } from "./modules/custom-fields.ts";
import { CUSTOM_OBJECTS } from "./modules/custom-objects.ts";
import { DAM } from "./modules/dam.ts";
import { DATA_LIFECYCLE } from "./modules/data-lifecycle.ts";
import { DATABASE_POLICIES } from "./modules/database-policies.ts";
import { DATABASE_SIGNATURE } from "./modules/database-signature.ts";
import { DEADLINES } from "./modules/deadlines.ts";
import { DEALS } from "./modules/deals.ts";
import { DISPATCH } from "./modules/dispatch.ts";
import { DOCUMENT_LIFECYCLE } from "./modules/document-lifecycle.ts";
import { DOCUMENT_LINKS } from "./modules/document-links.ts";
import { DOCUMENT_TEMPLATES } from "./modules/document-templates.ts";
import { DOCUMENTS } from "./modules/documents.ts";
import { DOMAINS } from "./modules/domains.ts";
import { DONATIONS } from "./modules/donations.ts";
import { DRIVE, DRIVE_FILES } from "./modules/drive.ts";
import { DUPLICATES } from "./modules/duplicates.ts";
import { E_PRESCRIBING } from "./modules/e-prescribing.ts";
import { EMPLOYEES } from "./modules/employees.ts";
import { ENRICHMENT } from "./modules/enrichment.ts";
import { ENROLLMENTS } from "./modules/enrollments.ts";
import { ENTITLEMENTS } from "./modules/entitlements.ts";
import { EXPENSES } from "./modules/expenses.ts";
import { FIELD_ACCESS } from "./modules/field-access.ts";
import { FIELD_ENCRYPTION } from "./modules/field-encryption.ts";
import { FIELD_HISTORY } from "./modules/field-history.ts";
import { FINANCING } from "./modules/financing.ts";
import { FLAGS } from "./modules/flags.ts";
import { FORECASTS } from "./modules/forecasts.ts";
import { FORMS } from "./modules/forms.ts";
import { FUNDING } from "./modules/funding.ts";
import { TARGETS } from "./modules/goals.ts";
import { GRANTS } from "./modules/grants.ts";
import { GUESTS } from "./modules/guests.ts";
import { HIRING } from "./modules/hiring.ts";
import { HOUSEKEEPING } from "./modules/housekeeping.ts";
import { IDEMPOTENCY } from "./modules/idempotency.ts";
import { IDENTITIES } from "./modules/identities.ts";
import { IMPORTS } from "./modules/imports.ts";
import { INBOX } from "./modules/inbox.ts";
import { INCIDENTS } from "./modules/incidents.ts";
import { INCOMING_WEBHOOKS } from "./modules/incoming-webhooks.ts";
import { INSPECTIONS } from "./modules/inspections.ts";
import { INVENTORY } from "./modules/inventory.ts";
import { INVITATIONS } from "./modules/invitations.ts";
import { INVOICES } from "./modules/invoices.ts";
import { JSONB_SCHEMAS } from "./modules/jsonb-schemas.ts";
import { KNOWLEDGE } from "./modules/knowledge.ts";
import { LEAD_SCORING } from "./modules/lead-scoring.ts";
import { LEASES } from "./modules/leases.ts";
import { LEAVE } from "./modules/leave.ts";
import { LEDGER } from "./modules/ledger.ts";
import { LEGAL_ENTITIES } from "./modules/legal-entities.ts";
import { LIMS } from "./modules/lims.ts";
import { MAIL_SYNC } from "./modules/mail-sync.ts";
import { MAINTENANCE } from "./modules/maintenance.ts";
import { MANUFACTURING } from "./modules/manufacturing.ts";
import { MEDICATIONS } from "./modules/medications.ts";
import { MEETINGS } from "./modules/meetings.ts";
import { TENANT } from "./modules/memberships.ts";
import { MEMORY } from "./modules/memory.ts";
import { MESSAGING } from "./modules/messaging.ts";
import { METRICS } from "./modules/metrics.ts";
import { MFA } from "./modules/mfa.ts";
import { MODERATION } from "./modules/moderation.ts";
import { NOTIFICATIONS } from "./modules/notifications.ts";
import { NUMBER_SEQUENCES } from "./modules/numbering.ts";
import { OAUTH_SERVER } from "./modules/oauth-server.ts";
import { OBSERVATIONS } from "./modules/observations.ts";
import { ONBOARDING } from "./modules/onboarding.ts";
import { OPTION_SETS } from "./modules/option-sets.ts";
import { ORDERS } from "./modules/orders.ts";
import { ORGANIZATIONS } from "./modules/organizations.ts";
import { OUTBOX } from "./modules/outbox.ts";
import { OWNER_STATEMENTS } from "./modules/owner-statements.ts";
import { PARTNERS } from "./modules/partners.ts";
import { PASSES } from "./modules/passes.ts";
import { PAYMENTS } from "./modules/payments.ts";
import { PAYROLL_EXPORT } from "./modules/payroll-export.ts";
import { PERIODS } from "./modules/periods.ts";
import { ACCESS } from "./modules/permissions.ts";
import { PGTAP } from "./modules/pgtap.ts";
import { PIPELINES } from "./modules/pipelines.ts";
import { POSTS } from "./modules/posts.ts";
import { PRINT_FORMATS } from "./modules/print-formats.ts";
import { PROFILES } from "./modules/profiles.ts";
import { PROJECT_BUDGETS } from "./modules/project-budgets.ts";
import { PROJECTS } from "./modules/projects.ts";
import { PROMOTIONS } from "./modules/promotions.ts";
import { PROMPTS } from "./modules/prompts.ts";
import { PUBLIC_HOLIDAYS } from "./modules/public-holidays.ts";
import { PUSH } from "./modules/push.ts";
import { QUALIFICATIONS } from "./modules/qualifications.ts";
import { JOBS } from "./modules/queue.ts";
import { QUOTES } from "./modules/quotes.ts";
import { RANK } from "./modules/rank.ts";
import { RATE_LIMIT } from "./modules/rate-limit.ts";
import { REACTIONS } from "./modules/reactions.ts";
import { READ_SETS } from "./modules/read-sets.ts";
import { REALTIME_TABLES } from "./modules/realtime-tables.ts";
import { RECORD_SHARES } from "./modules/record-shares.ts";
import { RECURRENCE } from "./modules/recurrence.ts";
import { REFERRALS } from "./modules/referrals.ts";
import { RELATIONS } from "./modules/relations.ts";
import { REMINDERS } from "./modules/reminders.ts";
import { RENTALS } from "./modules/rentals.ts";
import { REPORTS } from "./modules/reports.ts";
import { RESERVED_SLUGS } from "./modules/reserved-slugs.ts";
import { REVIEWS } from "./modules/reviews.ts";
import { RFQS } from "./modules/rfqs.ts";
import { RISKS } from "./modules/risks.ts";
import { ENSURE_RLS } from "./modules/rls-guard.ts";
import { ROW_SCOPES } from "./modules/row-scopes.ts";
import { SAVED_VIEWS } from "./modules/saved-views.ts";
import { SCORES } from "./modules/scores.ts";
import { SEARCH } from "./modules/search.ts";
import { SHARED_SIGNALS } from "./modules/security-events.ts";
import { SEEDS } from "./modules/seeds.ts";
import { SEGMENTS } from "./modules/segments.ts";
import { SEQUENCES } from "./modules/sequences.ts";
import { SERVICE_PRINCIPALS } from "./modules/service-accounts.ts";
import { SESSIONS } from "./modules/sessions.ts";
import { SETTINGS } from "./modules/settings.ts";
import { SHARE_LINKS } from "./modules/share-links.ts";
import { SHIFTS } from "./modules/shifts.ts";
import { SHIPMENTS } from "./modules/shipments.ts";
import { SICK_LEAVE } from "./modules/sick-leave.ts";
import { SIGNATURES } from "./modules/signatures.ts";
import { SIGNING_KEYS } from "./modules/signing-keys.ts";
import { SLA } from "./modules/sla.ts";
import { SSO } from "./modules/sso.ts";
import { STATE_MACHINE } from "./modules/state-machine.ts";
import { STORED_VALUE } from "./modules/stored-value.ts";
import { STREAMS } from "./modules/streams.ts";
import { SUBJECTS } from "./modules/subjects.ts";
import { SUBSCRIPTIONS } from "./modules/subscriptions.ts";
import { SUPPORT_SESSIONS } from "./modules/support.ts";
import { SYNC } from "./modules/sync.ts";
import { TAGS } from "./modules/tags.ts";
import { TAX } from "./modules/tax.ts";
import { TEAMS } from "./modules/teams.ts";
import { TELEPHONY } from "./modules/telephony.ts";
import { TEMPLATES } from "./modules/templates.ts";
import { TILLS } from "./modules/tills.ts";
import { TIME_ENTRIES } from "./modules/time-entries.ts";
import { TIME_RULES } from "./modules/time-rules.ts";
import { ACTIVITY } from "./modules/timeline.ts";
import { TRASH } from "./modules/trash.ts";
import { UPDATED_AT } from "./modules/updated-at.ts";
import { USAGE } from "./modules/usage.ts";
import { VECTOR_SEARCH } from "./modules/vector-search.ts";
import { VERCEL_MARKETPLACE } from "./modules/vercel-marketplace.ts";
import { VERSIONS } from "./modules/versions.ts";
import { WAITLIST } from "./modules/waitlist.ts";
import { WAREHOUSE } from "./modules/warehouse.ts";
import { WARRANTY } from "./modules/warranty.ts";
import { WEBHOOK_INBOX } from "./modules/webhook-inbox.ts";
import { WEBHOOKS } from "./modules/webhooks.ts";
import { WORKFLOW_BUILDER } from "./modules/workflow-editor.ts";
import { WORKFLOW_SDK_WORLD } from "./modules/workflow-sdk.ts";
import { WORKFLOWS } from "./modules/workflows.ts";
import { applyTenantScope } from "./tenant-scope.ts";

/**
 * `definition` with what its machines add: the state-machine block it keeps
 * their history in when installed, and the machines it contributes to it.
 */
function withMachines(definition: BlockSqlDefinition): BlockSqlDefinition {
  const { machines } = definition;

  if (machines === undefined) {
    return definition;
  }

  for (const machine of machines) {
    checkMachine(definition.name, machine);
  }

  const contributed = definition.contributes?.["state-machine"];

  return {
    ...definition,
    integrates: [
      ...new Set([...(definition.integrates ?? []), "state-machine"]),
    ],
    contributes: {
      ...definition.contributes,
      "state-machine": (own, target) => [
        ...(contributed?.(own, target) ?? []),
        ...declaredMachines(own, machines),
      ],
    },
  };
}

function built(source: BlockSqlDefinition): BlockSql {
  const definition = withMachines(source);
  let cached: string | undefined;

  return {
    ...definition,
    get sql() {
      if (cached === undefined) {
        const ctx = moduleContext(definition.name, {});

        cached = applyActorWriteGuards(
          applyTenantScope(bodyWithMachines(definition, ctx, {}), ctx),
          {},
        );
      }

      return cached;
    },
  };
}

export function moduleSource(
  name: string,
  layout: BlockSqlLayout = {},
  installed?: readonly string[],
): string | undefined {
  const module = SQL_MODULES[name];

  return module === undefined
    ? undefined
    : bodyWithMachines(module, moduleContext(name, layout, installed), layout);
}

// Outside tenant scope a module checks the caller itself, so the tenant
// module and the access contract drop from what it needs. They are what
// tenant scope runs on, so they always run in it.
const TENANT_PROVIDERS: ReadonlySet<string> = new Set([
  "memberships",
  "permissions",
]);

/**
 * The scope `name` runs in for `layout`: its own, then `sql.scope`, then
 * `tenant`.
 */
export function blockScope(name: string, layout: BlockSqlLayout): BlockScope {
  if (TENANT_PROVIDERS.has(name)) {
    return "tenant";
  }

  return layout.modules?.[name]?.scope ?? layout.scope ?? "tenant";
}

const requiresOf = (
  module: BlockSql,
  layout: BlockSqlLayout,
): readonly string[] => {
  const requires =
    module.dependencies?.(layout) ??
    (layout.entitlementsProvider && module.providerRequires
      ? module.providerRequires
      : module.requires);

  return blockScope(module.name, layout) === "tenant"
    ? requires
    : requires.filter((name) => !TENANT_PROVIDERS.has(name));
};

/**
 * Why `module` can't run in its scope for `layout`, or undefined. The tenant
 * module and the access contract run wherever a tenant-scoped module needs
 * them.
 */
function scopeProblem(
  module: BlockSql,
  layout: BlockSqlLayout,
): string | undefined {
  if (TENANT_PROVIDERS.has(module.name)) {
    return undefined;
  }

  const scope = blockScope(module.name, layout);
  const scopes = module.scopes ?? BLOCK_SCOPES;

  if (scopes.includes(scope)) {
    return undefined;
  }

  const own = layout.modules?.[module.name]?.scope !== undefined;

  return `blocks.${module.name}: the ${module.name} module runs in ${scopes.join(" or ")} scope, not ${scope}${own ? "" : " (from database.sql.owner)"}. ${scopes.includes("tenant") ? `Set blocks.${module.name}.owner to "tenant" or remove the block.` : "Remove the block."}`;
}

/** New modules go at the end: the position is part of the file name. */
export const SQL_MODULES: Readonly<Record<string, BlockSql>> =
  Object.fromEntries(
    [
      built(UPDATED_AT),
      built(ACTOR),
      built(AUDIT),
      built(TENANT),
      built(INVITATIONS),
      built(RESERVED_SLUGS),
      built(JOBS),
      built(IDEMPOTENCY),
      built(WEBHOOK_INBOX),
      built(REALTIME_TABLES),
      built(JSONB_SCHEMAS),
      built(PGTAP),
      built(GRANTS),
      built(READ_SETS),
      built(MFA),
      built(ENTITLEMENTS),
      built(RATE_LIMIT),
      built(VECTOR_SEARCH),
      built(ACCESS),
      built(SUPPORT_SESSIONS),
      built(ORGANIZATIONS),
      built(PROFILES),
      built(OUTBOX),
      built(NOTIFICATIONS),
      built(WEBHOOKS),
      built(SESSIONS),
      built(INCOMING_WEBHOOKS),
      built(API_KEYS),
      built(SETTINGS),
      built(USAGE),
      built(BILLING),
      built(FLAGS),
      built(COMMENTS),
      built(ATTACHMENTS),
      built(DATA_LIFECYCLE),
      built(SSO),
      built(ONBOARDING),
      built(WAITLIST),
      built(ANNOUNCEMENTS),
      built(STREAMS),
      built(CREDENTIALS),
      built(WORKFLOWS),
      built(WORKFLOW_SDK_WORLD),
      built(WORKFLOW_BUILDER),
      built(CHAT_SDK_STATE),
      built(INBOX),
      built(AI_CHAT),
      built(AI_FILES),
      built(KNOWLEDGE),
      built(MEMORY),
      built(AGENTS_MODULE),
      built(CONNECTORS),
      built(AI_TASKS),
      built(PUSH),
      built(AI_CACHE),
      built(AI_PROVIDERS),
      built(NUMBER_SEQUENCES),
      built(TEAMS),
      built(TAGS),
      built(STATE_MACHINE),
      built(CUSTOM_FIELDS),
      built(SHARE_LINKS),
      built(REMINDERS),
      built(IMPORTS),
      built(SUBJECTS),
      built(RANK),
      built(SAVED_VIEWS),
      built(RELATIONS),
      built(BULK),
      built(SEARCH),
      built(METRICS),
      built(CALENDAR),
      built(BOOKINGS),
      built(VERSIONS),
      built(TRASH),
      built(REACTIONS),
      built(APPROVALS),
      built(ACCESS_REQUESTS),
      built(DOCUMENTS),
      built(CATALOG),
      built(INVENTORY),
      built(DRIVE),
      built(DRIVE_FILES),
      built(ORDERS),
      built(PROMOTIONS),
      built(FORMS),
      built(SIGNATURES),
      built(TIME_ENTRIES),
      built(IDENTITIES),
      built(SERVICE_PRINCIPALS),
      built(TEMPLATES),
      built(PIPELINES),
      built(PARTIES),
      built(ACTIVITIES),
      built(DEALS),
      ...DECLARED_BLOCK_SQL_MODULES.map((definition) => built(definition)),
      built(QUOTES),
      built(INVOICES),
      built(SLA),
      built(TARGETS),
      built(HIRING),
      built(EMPLOYEES),
      built(COLLECTIONS),
      built(SIGNING_KEYS),
      built(SHARED_SIGNALS),
      built(OAUTH_SERVER),
      built(DOMAINS),
      built(MODERATION),
      built(REVIEWS),
      built(LEAVE),
      built(RULES),
      built(VERCEL_MARKETPLACE),
      built(LEDGER),
      built(ASSETS),
      built(SCORES),
      built(ENROLLMENTS),
      built(GUESTS),
      built(PASSES),
      built(BILLABLE_TIME),
      built(LEASES),
      built(EXPENSES),
      built(DONATIONS),
      built(DISPATCH),
      built(SHIPMENTS),
      built(CONTRACTS),
      built(COMPLIANCE),
      built(INCIDENTS),
      built(COURSES),
      built(MESSAGING),
      built(CHANNELS),
      built(ACTIVITY),
      built(MAIL_SYNC),
      built(SEGMENTS),
      built(ASSIGNMENT),
      built(ENRICHMENT),
      built(FORECASTS),
      built(FIELD_HISTORY),
      built(SEQUENCES),
      built(LEAD_SCORING),
      built(POSTS),
      built(FIELD_ENCRYPTION),
      built(CONTENT),
      built(QUALIFICATIONS),
      built(RISKS),
      built(SHIFTS),
      built(ACCOUNTING),
      built(ACKNOWLEDGEMENTS),
      built(CONSENTS),
      built(OBSERVATIONS),
      built(MEDICATIONS),
      built(CARE_PLANS),
      built(CASES),
      built(INSPECTIONS),
      built(MANUFACTURING),
      built(BANKING),
      built(MEETINGS),
      built(LEGAL_ENTITIES),
      built(FUNDING),
      built(PAYROLL_EXPORT),
      built(MAINTENANCE),
      built(WARRANTY),
      built(DAM),
      built(TAX),
      built(DOCUMENT_TEMPLATES),
      built(LIMS),
      built(APPRAISALS),
      built(WAREHOUSE),
      built(RFQS),
      built(TILLS),
      built(CLINICAL_DECISION_SUPPORT),
      built(PERIODS),
      built(DEADLINES),
      built(COMMISSIONS),
      built(REFERRALS),
      built(RECURRENCE),
      built(HOUSEKEEPING),
      built(SEEDS),
      built(E_PRESCRIBING),
      built(AGENT_CHECKOUT),
      built(ADVISORIES),
      built(PROMPTS),
      built(AI_EVALS),
      built(AI_GUARDRAILS),
      built(OPTION_SETS),
      // After the numbered modules. An earlier slot renumbers every later file.
      built(PARTNERS),
      built(PROJECTS),
      built(ENSURE_RLS),
      built(RECORD_SHARES),
      built(RENTALS),
      built(FINANCING),
      built(SUBSCRIPTIONS),
      built(STORED_VALUE),
      built(DOCUMENT_LIFECYCLE),
      built(DOCUMENT_LINKS),
      built(PRINT_FORMATS),
      built(REPORTS),
      built(SYNC),
      built(CAMPAIGNS),
      built(TELEPHONY),
      built(FIELD_ACCESS),
      built(ROW_SCOPES),
      built(PUBLIC_HOLIDAYS),
      built(ATTENDANCE),
      built(SICK_LEAVE),
      built(TIME_RULES),
      built(PROJECT_BUDGETS),
      built(DUPLICATES),
      built(CONNECTIONS),
      built(PAYMENTS),
      built(CREDITS),
      built(CUSTOM_OBJECTS),
      built(OWNER_STATEMENTS),
      built(DATABASE_SIGNATURE),
      built(DATABASE_POLICIES),
    ].map((module) => [module.name, module]),
  );

export const ORDER: readonly string[] = Object.keys(SQL_MODULES);

/** Where a module renders: its own position, or just ahead of `before`. */
function renderPosition(module: BlockSql): number {
  return module.before === undefined
    ? ORDER.indexOf(module.name)
    : ORDER.indexOf(module.before) - 0.5;
}

bindModuleRegistry({ modules: SQL_MODULES, resolve: resolveBlocks });

/** The modules a composite block stands for, through its parts. */
function compositeModules(name: string): string[] | undefined {
  const manifest = PRESET_CATALOG.manifests.find((each) => each.name === name);

  if (manifest?.composes === undefined) {
    return undefined;
  }

  const parts = manifest.composes.flatMap(
    (part) => compositeModules(part) ?? [part],
  );

  return [...manifest.sql, ...parts];
}

/**
 * The modules to install for `names`, dependencies first. A composite block
 * stands for the modules of its parts. Throws on an unknown name.
 */
export function resolveBlocks(
  names: readonly string[],
  layout: BlockSqlLayout = {},
): BlockSql[] {
  const ordered: BlockSql[] = [];

  const visit = (name: string, from?: string): void => {
    const module = SQL_MODULES[name];

    if (!module) {
      throw new TypeError(
        `Unknown SQL module "${name}"${from ? ` (required by ${from})` : ""}. Available: ${Object.keys(SQL_MODULES).join(", ")}`,
      );
    }

    if (ordered.includes(module)) {
      return;
    }

    const problem = scopeProblem(module, layout);

    if (problem) {
      throw new TypeError(
        from ? `${problem} It is required by ${from}.` : problem,
      );
    }

    for (const dependency of requiresOf(module, layout)) {
      visit(dependency, name);
    }

    ordered.push(module);
  };

  for (const name of names) {
    if (name in SQL_MODULES) {
      visit(name);
      continue;
    }

    for (const module of compositeModules(name) ?? [name]) {
      visit(module);
    }
  }

  // Modules that share a position sort by name, so the rendered SQL doesn't
  // depend on the order of the app's `blocks` keys.
  return ordered.toSorted(
    (a, b) =>
      renderPosition(a) - renderPosition(b) || a.name.localeCompare(b.name),
  );
}

/**
 * Throws on a `blocks` key that names no module, or a mode a module doesn't
 * support.
 */
export function checkModules(
  config: AnyBlocksConfig = {},
  registry: Readonly<Record<string, BlockSql>> = SQL_MODULES,
): void {
  for (const [name, entry] of Object.entries(config)) {
    const module = registry[name];

    if (!module) {
      throw new TypeError(
        `blocks.${name}: there is no SQL module "${name}". Modules: ${Object.keys(registry).join(", ")}`,
      );
    }

    // The jobs module writes everything into better_supabase, so a schema
    // would only point the modules that call it at functions that don't exist.
    if (
      name === "queue" &&
      entry?.schema !== undefined &&
      entry.schema !== "better_supabase"
    ) {
      throw new TypeError(
        "blocks.queue.schema: the queue block always installs in better_supabase. Remove schema.",
      );
    }

    const mode = entry?.mode ?? "managed";
    const modes = module.modes ?? ["managed"];

    if (!modes.includes(mode)) {
      throw new TypeError(
        `blocks.${name}.mode: the ${name} module supports ${modes.join(", ")}, not ${mode}`,
      );
    }
  }
}

/**
 * Throws on a migration-only option (`migrationOptionUses`) for a block that
 * runs over none of the app's tables (`ownTables`).
 */
export function checkMigrationOptions(
  config: AnyBlocksConfig = {},
  ownTables?: Readonly<Record<string, string>>,
): void {
  for (const use of migrationOptionUses(config)) {
    const overAppTables =
      ownTables !== undefined &&
      moduleContext(use.module, { modules: config, ownTables }).appOwned
        .length > 0;

    if (!overAppTables) {
      throw new TypeError(
        `${use.message} It fits only a block over a table your schema already has: remove the option, or keep it while you migrate that table.`,
      );
    }
  }
}
