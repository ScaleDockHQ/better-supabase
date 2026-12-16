import type { CampaignsEvents } from "../../blocks/campaigns/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { CampaignNames } from "./campaigns-names.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { campaignFunctions } from "./campaigns-functions.ts";
import { campaignNames, launchApprovals } from "./campaigns-names.ts";

const CAMPAIGN_PAYLOAD = [
  "organizationId",
  "id",
  "key",
  "name",
  "channel",
  "status",
  "segmentId",
  "subjectType",
] as const;

const RECIPIENT_PAYLOAD = [
  "organizationId",
  "id",
  "campaignId",
  "subjectType",
  "subjectId",
  "channel",
  "reason",
] as const;

const SUPPRESSION_PAYLOAD = [
  "organizationId",
  "id",
  "channel",
  "reason",
  "source",
] as const;

const EVENTS: BlockSqlEvents<CampaignsEvents> = {
  "campaign.created": { subject: "campaigns", payload: [...CAMPAIGN_PAYLOAD] },
  "campaign.updated": { subject: "campaigns", payload: [...CAMPAIGN_PAYLOAD] },
  "campaign.launched": { subject: "campaigns", payload: [...CAMPAIGN_PAYLOAD] },
  "campaign.sent": { subject: "campaigns", payload: [...CAMPAIGN_PAYLOAD] },
  "campaign.cancelled": {
    subject: "campaigns",
    payload: [...CAMPAIGN_PAYLOAD],
  },
  "campaign.test_sent": {
    subject: "campaigns",
    payload: [...CAMPAIGN_PAYLOAD, "addressCount"],
  },
  "campaign_recipient.skipped": {
    subject: "campaigns",
    payload: [...RECIPIENT_PAYLOAD],
    retries: true,
  },
  "campaign_recipient.bounced": {
    subject: "campaigns",
    payload: [...RECIPIENT_PAYLOAD],
    retries: true,
  },
  "campaign_recipient.complained": {
    subject: "campaigns",
    payload: [...RECIPIENT_PAYLOAD],
    retries: true,
  },
  "campaign_recipient.unsubscribed": {
    subject: "campaigns",
    payload: [...RECIPIENT_PAYLOAD],
    retries: true,
  },
  "campaign_suppression.created": {
    subject: "campaign-suppressions",
    payload: [...SUPPRESSION_PAYLOAD],
  },
  "campaign_suppression.deleted": {
    subject: "campaign-suppressions",
    payload: [...SUPPRESSION_PAYLOAD],
  },
  "campaign_conversion.recorded": {
    subject: "campaigns",
    payload: [
      "organizationId",
      "id",
      "campaignId",
      "recipientId",
      "subjectType",
      "subjectId",
      "value",
      "currency",
    ],
    retries: true,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    campaign: { table: "campaigns", singular: "campaign", primary: true },
    campaign_recipient: { table: "recipients", singular: "campaign_recipient" },
    campaign_suppression: {
      table: "suppressions",
      singular: "campaign_suppression",
    },
    campaign_conversion: {
      table: "conversions",
      singular: "campaign_conversion",
    },
  },
  events: EVENTS,
  options: ["addresses", "launchApproval"],
  tables: {
    campaigns: {
      name: "campaigns",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        key: "key",
        name: "name",
        channel: "channel",
        status: "status",
        segment: "segment_id",
        subjectType: "subject_type",
        subjectLine: "subject_line",
        bodyText: "body_text",
        bodyHtml: "body_html",
        templateId: "template_id",
        consentPurpose: "consent_purpose",
        throttle: "throttle_per_minute",
        scheduledAt: "scheduled_at",
        launchedAt: "launched_at",
        completedAt: "completed_at",
        recipientCount: "recipient_count",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    recipients: {
      name: "campaign_recipients",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        campaign: "campaign_id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        address: "address",
        variables: "variables",
        status: "status",
        reason: "reason",
        provider: "provider",
        providerMessageId: "provider_message_id",
        error: "error",
        claimedAt: "claimed_at",
        sentAt: "sent_at",
        openedAt: "opened_at",
        clickedAt: "clicked_at",
        repliedAt: "replied_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    suppressions: {
      name: "campaign_suppressions",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        channel: "channel",
        address: "address",
        reason: "reason",
        source: "source",
        campaign: "campaign_id",
        detail: "detail",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    conversions: {
      name: "campaign_conversions",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        campaign: "campaign_id",
        recipient: "recipient_id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        reference: "reference",
        value: "value",
        currency: "currency",
        occurredAt: "occurred_at",
        detail: "detail",
      },
    },
    testSends: {
      name: "campaign_test_sends",
      app: {},
      lifecycle: { tenant: "tenant", user: "sentBy", export: true },
      columns: {
        id: "id",
        campaign: "campaign_id",
        tenant: "tenant_id",
        address: "address",
        sentBy: "sent_by",
        createdAt: "created_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext, n: CampaignNames): string {
  const { t, c, r, s, v, x } = n;
  const segments = n.segments;
  const policy = (table: string): string => `${ctx.tableName(table).name}_read`;
  const index = (name: string): string => ctx.naming.rename(name);

  return `create table if not exists ${t("campaigns")} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("key")} text not null check (${c("key")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${c("name")} text not null check (length(${c("name")}) between 1 and 200),
  ${c("channel")} text not null check (${c("channel")} in ('email', 'sms', 'whatsapp')),
  ${c("status")} text not null default 'draft' check (${c("status")} in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  ${c("segment")} uuid references ${segments.table("segments")} (${segments.col("segments", "id")}) on delete set null,
  ${c("subjectType")} text,
  ${c("subjectLine")} text check (length(${c("subjectLine")}) <= 998),
  ${c("bodyText")} text not null check (length(${c("bodyText")}) between 1 and 100000),
  ${c("bodyHtml")} text check (length(${c("bodyHtml")}) <= 500000),
  ${c("templateId")} uuid,
  ${c("consentPurpose")} text check (${c("consentPurpose")} ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  ${c("throttle")} integer not null default 60 check (${c("throttle")} between 1 and 10000),
  ${c("scheduledAt")} timestamptz,
  ${c("launchedAt")} timestamptz,
  ${c("completedAt")} timestamptz,
  ${c("recipientCount")} integer not null default 0,
  ${c("createdBy")} uuid references auth.users (id) on delete set null,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique (${c("tenant")}, ${c("key")})
);
create index if not exists ${index("campaigns_status_idx")} on ${t("campaigns")} (${c("status")}, ${c("scheduledAt")}) where ${c("status")} in ('scheduled', 'sending');
create index if not exists ${index("campaigns_segment_idx")} on ${t("campaigns")} (${c("segment")}) where ${c("segment")} is not null;
create index if not exists ${index("campaigns_created_by_idx")} on ${t("campaigns")} (${c("createdBy")}) where ${c("createdBy")} is not null;
${lockTable(t("campaigns"), { read: true })}
create table if not exists ${t("recipients")} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("campaign")} uuid not null references ${t("campaigns")} (${c("id")}) on delete cascade,
  ${r("tenant")} ${ctx.idType} not null,
  ${r("subjectType")} text not null,
  ${r("subjectId")} text not null,
  ${r("address")} text,
  ${r("variables")} jsonb not null default '{}'::jsonb,
  ${r("status")} text not null default 'queued' check (${r("status")} in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  ${r("reason")} text check (length(${r("reason")}) <= 200),
  ${r("provider")} text,
  ${r("providerMessageId")} text,
  ${r("error")} text check (length(${r("error")}) <= 2000),
  ${r("claimedAt")} timestamptz,
  ${r("sentAt")} timestamptz,
  ${r("openedAt")} timestamptz,
  ${r("clickedAt")} timestamptz,
  ${r("repliedAt")} timestamptz,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  unique (${r("campaign")}, ${r("subjectType")}, ${r("subjectId")})
);
create index if not exists ${index("campaign_recipients_queue_idx")} on ${t("recipients")} (${r("campaign")}, ${r("status")}, ${r("id")});
create index if not exists ${index("campaign_recipients_message_idx")} on ${t("recipients")} (${r("provider")}, ${r("providerMessageId")}) where ${r("providerMessageId")} is not null;
create index if not exists ${index("campaign_recipients_subject_idx")} on ${t("recipients")} (${r("tenant")}, ${r("subjectType")}, ${r("subjectId")}, ${r("sentAt")} desc);
create index if not exists ${index("campaign_recipients_address_idx")} on ${t("recipients")} (${r("tenant")}, ${r("address")});
create index if not exists ${index("campaign_recipients_sending_idx")} on ${t("recipients")} (${r("campaign")}, ${r("claimedAt")}) where ${r("claimedAt")} is not null;
${lockTable(t("recipients"), { read: true })}
create table if not exists ${t("suppressions")} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("channel")} text not null default '*' check (${s("channel")} in ('*', 'email', 'sms', 'whatsapp')),
  ${s("address")} text not null check (${s("address")} = lower(btrim(${s("address")})) and length(${s("address")}) between 1 and 320),
  ${s("reason")} text not null check (${s("reason")} in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  ${s("source")} text check (length(${s("source")}) <= 100),
  ${s("campaign")} uuid references ${t("campaigns")} (${c("id")}) on delete set null,
  ${s("detail")} jsonb not null default '{}'::jsonb,
  ${s("createdBy")} uuid references auth.users (id) on delete set null,
  ${s("createdAt")} timestamptz not null default now(),
  unique (${s("tenant")}, ${s("channel")}, ${s("address")})
);
create index if not exists ${index("campaign_suppressions_campaign_idx")} on ${t("suppressions")} (${s("campaign")}) where ${s("campaign")} is not null;
create index if not exists ${index("campaign_suppressions_created_by_idx")} on ${t("suppressions")} (${s("createdBy")}) where ${s("createdBy")} is not null;
${lockTable(t("suppressions"), { read: true })}
create table if not exists ${t("conversions")} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("campaign")} uuid not null references ${t("campaigns")} (${c("id")}) on delete cascade,
  ${v("recipient")} uuid not null references ${t("recipients")} (${r("id")}) on delete cascade,
  ${v("tenant")} ${ctx.idType} not null,
  ${v("subjectType")} text not null,
  ${v("subjectId")} text not null,
  ${v("reference")} text check (length(${v("reference")}) <= 200),
  ${v("value")} bigint check (${v("value")} >= 0),
  ${v("currency")} text check (${v("currency")} ~ '^[A-Z]{3}$'),
  ${v("occurredAt")} timestamptz not null default now(),
  ${v("detail")} jsonb not null default '{}'::jsonb,
  check ((${v("value")} is null) = (${v("currency")} is null))
);
create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("conversions").name}_reference_key`)} on ${t("conversions")} (${v("campaign")}, ${v("reference")}) where ${v("reference")} is not null;
create index if not exists ${index("campaign_conversions_recipient_idx")} on ${t("conversions")} (${v("recipient")});
${lockTable(t("conversions"), { read: true })}
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table if not exists ${t("testSends")} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("campaign")} uuid not null references ${t("campaigns")} (${c("id")}) on delete cascade,
  ${x("tenant")} ${ctx.idType} not null,
  ${x("address")} text not null check (length(${x("address")}) between 1 and 320),
  ${x("sentBy")} uuid references auth.users (id) on delete set null,
  ${x("createdAt")} timestamptz not null default now()
);
create index if not exists ${index("campaign_test_sends_campaign_idx")} on ${t("testSends")} (${x("campaign")}, ${x("createdAt")});
create index if not exists ${index("campaign_test_sends_tenant_idx")} on ${t("testSends")} (${x("tenant")}, ${x("createdAt")});
create index if not exists ${index("campaign_test_sends_sent_by_idx")} on ${t("testSends")} (${x("sentBy")}) where ${x("sentBy")} is not null;
${lockTable(t("testSends"), { read: true })}
${renderPolicy(makePolicy({ table: t("campaigns"), name: policy("campaigns"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), n.read) }), { target: t("campaigns") })}
${renderPolicy(makePolicy({ table: t("recipients"), name: policy("recipients"), command: "select", roles: ["authenticated"], using: ctx.scope.check(r("tenant"), n.read) }), { target: t("recipients") })}
${renderPolicy(makePolicy({ table: t("suppressions"), name: policy("suppressions"), command: "select", roles: ["authenticated"], using: ctx.scope.check(s("tenant"), n.read) }), { target: t("suppressions") })}
${renderPolicy(makePolicy({ table: t("conversions"), name: policy("conversions"), command: "select", roles: ["authenticated"], using: ctx.scope.check(v("tenant"), n.read) }), { target: t("conversions") })}
${renderPolicy(makePolicy({ table: t("testSends"), name: policy("testSends"), command: "select", roles: ["authenticated"], using: ctx.scope.check(x("tenant"), n.read) }), { target: t("testSends") })}
`;
}

function build(ctx: BlockSqlContext): string {
  const n = campaignNames(ctx);

  return `${schemaPreamble(ctx)}
-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
${tables(ctx, n)}${campaignFunctions(ctx, n)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "upsert_campaign", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "get_campaign", args: ["uuid"], returns: "jsonb" },
    { name: "page_campaigns", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "launch_campaign",
      args: ["uuid", "timestamptz", "integer"],
      returns: "jsonb",
    },
    {
      name: "preview_campaign_audience",
      args: ["uuid", "integer", "boolean"],
      returns: "jsonb",
    },
    {
      name: "claim_campaign_test_send",
      args: ["uuid", "text[]"],
      returns: "jsonb",
    },
    {
      name: "request_campaign_launch_approval",
      args: ["uuid", "integer", "text"],
      returns: "jsonb",
    },
    { name: "cancel_campaign", args: ["uuid"], returns: "jsonb" },
    { name: "campaign_stats", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_campaign_recipients",
      args: ["uuid", "text", "integer", "uuid"],
      returns: "jsonb",
    },
    {
      name: "add_campaign_suppression",
      args: ["{id}", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "remove_campaign_suppression", args: ["uuid"], returns: "boolean" },
    {
      name: "list_campaign_suppressions",
      args: ["{id}", "text", "integer", "uuid"],
      returns: "jsonb",
    },
    {
      name: "is_campaign_address_suppressed",
      args: ["{id}", "text", "text"],
      returns: "boolean",
    },
    {
      name: "claim_campaign_batch",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    {
      name: "record_campaign_delivery",
      args: ["uuid", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "record_campaign_feedback",
      args: ["text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "unsubscribe_campaign_address",
      args: ["{id}", "text", "text", "uuid", "text"],
      returns: "jsonb",
    },
    {
      name: "record_campaign_conversion",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "bigint",
        "text",
        "text",
        "integer",
      ],
      returns: "jsonb",
    },
  ];
}

/**
 * With `options.launchApproval`, the block files launch approvals itself. An
 * approved request only unlocks `launch_campaign`; nothing runs on approval.
 */
const CONTRIBUTES: BlockContributes = {
  approvals: (own) =>
    launchApprovals(own) === undefined
      ? []
      : [
          {
            subject: own.naming.rename("campaign"),
            access: "declared",
            filedBy: "block",
            approve: () => "null;",
          },
        ],
};

export const CAMPAIGNS: BlockSqlDefinition = {
  name: "campaigns",
  scopes: ["tenant"],
  title: "Campaigns",
  description:
    "Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.",
  requires: ["memberships", "permissions", "subjects", "segments"],
  integrates: ["consents", "approvals", "outbox", "audit", "data-lifecycle"],
  contributes: CONTRIBUTES,
  target: "schema",
  modes: ["managed"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
