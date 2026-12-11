import type { BlockSqlContext } from "../context.ts";
import type { CampaignNames } from "./campaigns-names.ts";

import { sqlString } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { recordGuard } from "../record-guard.ts";
import {
  fail,
  pageSize,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { keysetBefore } from "./keyset.ts";

/** The `campaign.*` event of `row`, a campaigns row. */
function campaignRecord(
  ctx: BlockSqlContext,
  n: CampaignNames,
  event: string,
  row: string,
  key = false,
): string {
  return ctx.record({
    type: event,
    payload: `jsonb_build_object('organizationId', ${row}.${n.c("tenant")}, 'id', ${row}.${n.c("id")}, 'key', ${row}.${n.c("key")}, 'name', ${row}.${n.c("name")}, 'channel', ${row}.${n.c("channel")}, 'status', ${row}.${n.c("status")}, 'segmentId', ${row}.${n.c("segment")}, 'subjectType', ${row}.${n.c("subjectType")})`,
    subject: `'campaigns/' || ${row}.${n.c("id")}::text`,
    tenant: `${row}.${n.c("tenant")}::text`,
    ...(key
      ? { key: `${sqlString(`${event}:`)} || ${row}.${n.c("id")}::text` }
      : {}),
    audit: key
      ? false
      : {
          category: "data",
          targetType: "campaign",
          recordId: `${row}.${n.c("id")}::text`,
          targetLabel: `${row}.${n.c("name")}`,
        },
  });
}

/** The `campaign_recipient.*` event of `row`, a recipients row. */
function recipientRecord(
  ctx: BlockSqlContext,
  n: CampaignNames,
  event: string,
  row: string,
  channel: string,
): string {
  return ctx.record({
    type: event,
    payload: `jsonb_build_object('organizationId', ${row}.${n.r("tenant")}, 'id', ${row}.${n.r("id")}, 'campaignId', ${row}.${n.r("campaign")}, 'subjectType', ${row}.${n.r("subjectType")}, 'subjectId', ${row}.${n.r("subjectId")}, 'channel', ${channel}, 'reason', ${row}.${n.r("reason")})`,
    subject: `'campaigns/' || ${row}.${n.r("campaign")}::text`,
    tenant: `${row}.${n.r("tenant")}::text`,
    key: `${sqlString(`${event}:`)} || ${row}.${n.r("id")}::text`,
    audit: false,
  });
}

/** The `campaign_suppression.*` event of `row`, a suppressions row. */
function suppressionRecord(
  ctx: BlockSqlContext,
  n: CampaignNames,
  event: string,
  row: string,
): string {
  return ctx.record({
    type: event,
    payload: `jsonb_build_object('organizationId', ${row}.${n.s("tenant")}, 'id', ${row}.${n.s("id")}, 'channel', ${row}.${n.s("channel")}, 'reason', ${row}.${n.s("reason")}, 'source', ${row}.${n.s("source")})`,
    subject: `'campaign-suppressions/' || ${row}.${n.s("id")}::text`,
    tenant: `${row}.${n.s("tenant")}::text`,
    audit: false,
  });
}

/** The recipient rows a segment's members become, one branch per subject type. */
function recipientBranches(ctx: BlockSqlContext, n: CampaignNames): string {
  const unknown = fail(
    "CAMPAIGN_AUDIENCE_UNKNOWN",
    "No campaign audience is configured for the segment's subject type; set blocks.campaigns.options.addresses",
    "22023",
  );

  if (n.audiences.length === 0) {
    return unknown;
  }

  const branch = (audience: (typeof n.audiences)[number]): string => {
    const { subject } = audience;

    const address = Object.entries(audience.channels)
      .map(
        ([channel, column]) =>
          `when ${sqlString(channel)} then nullif(lower(btrim(s.${column}::text)), '')`,
      )
      .join("\n            ");

    const variables = Object.entries(audience.variables)
      .map(([name, column]) => `${sqlString(name)}, s.${column}`)
      .join(", ");

    return `if v_type = ${sqlString(subject.type)} then
    insert into ${n.t("recipients")} (${n.r("campaign")}, ${n.r("tenant")}, ${n.r("subjectType")}, ${n.r("subjectId")}, ${n.r("address")}, ${n.r("variables")}, ${n.r("status")}, ${n.r("reason")})
    select v_row.${n.c("id")}, v_row.${n.c("tenant")}, v_type, m.subject_id, a.address, jsonb_build_object(${variables}), case when a.address is null then 'skipped' else 'queued' end, case when a.address is null then 'no_address' end
    from (
      select y.${n.segments.col("members", "subjectId")} as subject_id
      from ${n.segments.table("members")} y
      where y.${n.segments.col("members", "segment")} = v_row.${n.c("segment")}
    ) m
    join ${subject.qualified} s on s.${subject.id}::text = m.subject_id and ${ctx.scope.eq(`s.${subject.tenant ?? ""}`, `v_row.${n.c("tenant")}`)}
    cross join lateral (select case v_row.${n.c("channel")}
            ${address}
            end as address) a
    on conflict do nothing;`;
  };

  return `${n.audiences.map(branch).join("\n  els")}
  else
    ${unknown}
  end if;`;
}

export function campaignFunctions(
  ctx: BlockSqlContext,
  n: CampaignNames,
): string {
  const { fn, t, c, r, s, v } = n;
  const campaignId = sqlString(ctx.resolved.entityNaming.rename("campaignId"));

  const campaignJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'key', ${row}.${c("key")}, 'name', ${row}.${c("name")}, 'channel', ${row}.${c("channel")}, 'status', ${row}.${c("status")}, 'segmentId', ${row}.${c("segment")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectLine', ${row}.${c("subjectLine")}, 'bodyText', ${row}.${c("bodyText")}, 'bodyHtml', ${row}.${c("bodyHtml")}, 'templateId', ${row}.${c("templateId")}, 'consentPurpose', ${row}.${c("consentPurpose")}, 'throttlePerMinute', ${row}.${c("throttle")}, 'scheduledAt', ${row}.${c("scheduledAt")}, 'launchedAt', ${row}.${c("launchedAt")}, 'completedAt', ${row}.${c("completedAt")}, 'recipientCount', ${row}.${c("recipientCount")}, 'createdBy', ${row}.${c("createdBy")}, 'createdAt', ${row}.${c("createdAt")}, 'updatedAt', ${row}.${c("updatedAt")})`;

  const recipientJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, ${campaignId}, ${row}.${r("campaign")}, 'subjectType', ${row}.${r("subjectType")}, 'subjectId', ${row}.${r("subjectId")}, 'address', ${row}.${r("address")}, 'status', ${row}.${r("status")}, 'reason', ${row}.${r("reason")}, 'provider', ${row}.${r("provider")}, 'providerMessageId', ${row}.${r("providerMessageId")}, 'error', ${row}.${r("error")}, 'sentAt', ${row}.${r("sentAt")}, 'openedAt', ${row}.${r("openedAt")}, 'clickedAt', ${row}.${r("clickedAt")}, 'repliedAt', ${row}.${r("repliedAt")})`;

  const suppressionJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'channel', ${row}.${s("channel")}, 'address', ${row}.${s("address")}, 'reason', ${row}.${s("reason")}, 'source', ${row}.${s("source")}, ${campaignId}, ${row}.${s("campaign")}, 'createdAt', ${row}.${s("createdAt")})`;

  const idKey = { expr: `x.${c("id")}`, dir: "desc", type: "uuid" } as const;

  const createdKeys = [
    { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
    idKey,
  ] as const;

  const campaignPage = {
    name: "page_campaigns",
    from: t("campaigns"),
    alias: "x",
    where: [
      `x.${c("tenant")} = page_campaigns.tenant`,
      filterAny("status", `x.${c("status")}`),
      filterAny("channel", `x.${c("channel")}`),
      `(v_search is null or x.${c("name")} ilike v_search or x.${c("key")} ilike v_search)`,
    ],
    keys: createdKeys,
    sorts: {
      createdAt: createdKeys,
      name: [
        { expr: `lower(x.${c("name")})`, dir: "asc", type: "text" },
        idKey,
      ],
      launchedAt: [
        {
          expr: `coalesce(x.${c("launchedAt")}, 'epoch'::timestamptz)`,
          dir: "desc",
          type: "timestamptz",
        },
        idKey,
      ],
    },
    facets: { status: `x.${c("status")}`, channel: `x.${c("channel")}` },
    rowJson: campaignJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("CAMPAIGN_INVALID", message, "22023"),
  } as const;

  const settle = `perform ${fn("campaign_settle")}`;

  const campaignMissing = fail(
    "CAMPAIGN_NOT_FOUND",
    "No campaign has this id",
    "P0002",
  );

  // A caller who can't read the campaign's organization gets the not-found
  // error of a missing id; a reader without campaigns.send gets forbidden.
  const campaignGuard = (message: string): string =>
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${c("tenant")}`,
      read: n.read,
      write: n.send,
      missing: campaignMissing,
      forbidden: fail("CAMPAIGN_FORBIDDEN", message),
      service: SERVICE_CALLER,
    });

  return `
-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function ${fn("upsert_campaign")}(tenant ${ctx.idType}, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old ${t("campaigns")};
  v_row ${t("campaigns")};
  v_id uuid;
  v_key text;
  v_name text;
  v_channel text;
  v_subject text;
  v_text text;
  v_html text;
  v_purpose text;
  v_throttle integer;
  v_segment uuid;
  v_type text;
  v_at timestamptz;
begin
  if not ${ctx.scope.can("upsert_campaign.tenant", n.write)} then
    ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.write to save a campaign")}
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    ${fail("CAMPAIGN_INVALID", "campaign must be an object", "22023")}
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from ${t("campaigns")} x
    where x.${c("id")} = v_id and x.${c("tenant")} = upsert_campaign.tenant for update;
    if v_old.${c("id")} is null then
      ${fail("CAMPAIGN_NOT_FOUND", "No campaign in this organization has this id", "P0002")}
    end if;
    if v_old.${c("status")} <> 'draft' then
      ${fail("CAMPAIGN_STATE", "Only a draft campaign can change", "55000")}
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old.${c("key")});
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old.${c("name")});
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old.${c("channel")});
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old.${c("subjectLine")} end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old.${c("bodyText")});
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old.${c("bodyHtml")} end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old.${c("consentPurpose")} end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old.${c("throttle")}, 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old.${c("segment")} end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old.${c("scheduledAt")} end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    ${fail("CAMPAIGN_INVALID", "A campaign needs a key of lowercase letters, digits, hyphens and underscores", "22023")}
  end if;
  if v_name is null or length(v_name) > 200 then
    ${fail("CAMPAIGN_INVALID", "A campaign needs a name of at most 200 characters", "22023")}
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    ${fail("CAMPAIGN_INVALID", "channel must be email, sms or whatsapp", "22023")}
  end if;
  if v_channel = 'email' and v_subject is null then
    ${fail("CAMPAIGN_INVALID", "An email campaign needs a subject line", "22023")}
  end if;
  if v_text is null then
    ${fail("CAMPAIGN_INVALID", "A campaign needs a text body", "22023")}
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    ${fail("CAMPAIGN_INVALID", "throttlePerMinute must be between 1 and 10000", "22023")}
  end if;
  if v_segment is not null then
    select x.${n.segments.col("segments", "subjectType")} into v_type from ${n.segments.table("segments")} x
    where x.${n.segments.col("segments", "id")} = v_segment and x.${n.segments.col("segments", "tenant")} = upsert_campaign.tenant;
    if v_type is null then
      ${fail("CAMPAIGN_INVALID", "segmentId names no segment in this organization", "22023")}
    end if;
  end if;
  if v_old.${c("id")} is null then
    insert into ${t("campaigns")} (${c("tenant")}, ${c("key")}, ${c("name")}, ${c("channel")}, ${c("segment")}, ${c("subjectType")}, ${c("subjectLine")}, ${c("bodyText")}, ${c("bodyHtml")}, ${c("templateId")}, ${c("consentPurpose")}, ${c("throttle")}, ${c("scheduledAt")}, ${c("createdBy")})
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update ${t("campaigns")} x set
      ${c("key")} = v_key, ${c("name")} = v_name, ${c("channel")} = v_channel,
      ${c("segment")} = v_segment, ${c("subjectType")} = v_type, ${c("subjectLine")} = v_subject,
      ${c("bodyText")} = v_text, ${c("bodyHtml")} = v_html,
      ${c("templateId")} = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x.${c("templateId")} end,
      ${c("consentPurpose")} = v_purpose, ${c("throttle")} = v_throttle,
      ${c("scheduledAt")} = v_at, ${c("updatedAt")} = now()
    where x.${c("id")} = v_old.${c("id")}
    returning * into v_row;
  end if;
  ${createdOrUpdated(`v_old.${c("id")} is null`, (verb) => campaignRecord(ctx, n, `campaign.${verb}`, "v_row"))}
  return ${campaignJson("v_row")};
exception when unique_violation then
  ${fail("CAMPAIGN_KEY_TAKEN", "Another campaign in this organization has this key", "23505")}
end;
$$;
${userGrant(`${fn("upsert_campaign")}(${ctx.idType}, jsonb)`)}

create or replace function ${fn("get_campaign")}(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select ${campaignJson("x")} from ${t("campaigns")} x
  where x.${c("id")} = get_campaign.campaign and ${ctx.scope.can(`x.${c("tenant")}`, n.read)}
$$;
${userGrant(`${fn("get_campaign")}(uuid)`)}

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function ${fn("page_campaigns")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(campaignPage)}
begin
  if not ${ctx.scope.can("page_campaigns.tenant", n.read)} then
    ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.read to list campaigns")}
  end if;
  ${listBody(campaignPage)}
end;
$$;
${userGrant(`${fn("page_campaigns")}(${ctx.idType}, jsonb)`)}

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function ${fn("campaign_settle")}(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
begin
  update ${t("campaigns")} x set ${c("status")} = 'sent', ${c("completedAt")} = now(), ${c("updatedAt")} = now()
  where x.${c("id")} = campaign_settle.campaign and x.${c("status")} = 'sending'
    and not exists (
      select 1 from ${t("recipients")} y
      where y.${r("campaign")} = x.${c("id")} and y.${r("status")} in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row.${c("id")} is not null then
    ${campaignRecord(ctx, n, "campaign.sent", "v_row", true)}
  end if;
end;
$$;
revoke execute on function ${fn("campaign_settle")}(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. Needs campaigns.send.
create or replace function ${fn("launch_campaign")}(campaign uuid, at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
  v_type text;
  v_when timestamptz;
  v_count integer;
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = launch_campaign.campaign for update;
  if v_row.${c("id")} is null then
    ${campaignMissing}
  end if;
  ${campaignGuard("You need campaigns.send to launch a campaign")}
  if v_row.${c("status")} <> 'draft' then
    ${fail("CAMPAIGN_STATE", "Only a draft campaign can launch", "55000")}
  end if;
  if v_row.${c("segment")} is null then
    ${fail("CAMPAIGN_AUDIENCE_MISSING", "A campaign needs a segment before it launches", "22023")}
  end if;
  perform ${n.segments.fn("evaluate_segment")}(v_row.${c("segment")});
  select x.${n.segments.col("segments", "subjectType")} into v_type from ${n.segments.table("segments")} x
  where x.${n.segments.col("segments", "id")} = v_row.${c("segment")};
  if v_type is null then
    ${fail("CAMPAIGN_AUDIENCE_MISSING", "The campaign's segment no longer exists", "22023")}
  end if;
  ${recipientBranches(ctx, n)}
  select count(*) into v_count from ${t("recipients")} y
  where y.${r("campaign")} = v_row.${c("id")} and y.${r("status")} = 'queued';
  v_when := coalesce(launch_campaign.at, v_row.${c("scheduledAt")}, now());
  update ${t("campaigns")} x set
    ${c("status")} = case when v_when > now() then 'scheduled' else 'sending' end,
    ${c("subjectType")} = v_type, ${c("scheduledAt")} = v_when, ${c("launchedAt")} = now(),
    ${c("recipientCount")} = v_count, ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${campaignRecord(ctx, n, "campaign.launched", "v_row")}
  ${settle}(v_row.${c("id")});
  return ${campaignJson("v_row")};
end;
$$;
${userGrant(`${fn("launch_campaign")}(uuid, timestamptz)`)}

-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function ${fn("cancel_campaign")}(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = cancel_campaign.campaign for update;
  if v_row.${c("id")} is null then
    ${campaignMissing}
  end if;
  ${campaignGuard("You need campaigns.send to cancel a campaign")}
  if v_row.${c("status")} not in ('draft', 'scheduled', 'sending') then
    ${fail("CAMPAIGN_STATE", "Only a draft, scheduled or sending campaign can be cancelled", "55000")}
  end if;
  update ${t("recipients")} y set ${r("status")} = 'skipped', ${r("reason")} = 'cancelled', ${r("updatedAt")} = now()
  where y.${r("campaign")} = v_row.${c("id")} and y.${r("status")} = 'queued';
  update ${t("campaigns")} x set ${c("status")} = 'cancelled', ${c("completedAt")} = now(), ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${campaignRecord(ctx, n, "campaign.cancelled", "v_row")}
  return ${campaignJson("v_row")};
end;
$$;
${userGrant(`${fn("cancel_campaign")}(uuid)`)}

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function ${fn("campaign_stats")}(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = campaign_stats.campaign;
  if v_row.${c("id")} is null or not ${ctx.scope.can(`v_row.${c("tenant")}`, n.read)} then
    ${fail("CAMPAIGN_NOT_FOUND", "No campaign you can read has this id", "P0002")}
  end if;
  return jsonb_build_object(
    ${campaignId}, v_row.${c("id")},
    'status', v_row.${c("status")},
    'recipients', (select count(*) from ${t("recipients")} y where y.${r("campaign")} = v_row.${c("id")}),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y.${r("status")} as status, count(*) as n from ${t("recipients")} y
      where y.${r("campaign")} = v_row.${c("id")} group by y.${r("status")}) z), '{}'::jsonb),
    'opened', (select count(*) from ${t("recipients")} y where y.${r("campaign")} = v_row.${c("id")} and y.${r("openedAt")} is not null),
    'clicked', (select count(*) from ${t("recipients")} y where y.${r("campaign")} = v_row.${c("id")} and y.${r("clickedAt")} is not null),
    'replied', (select count(*) from ${t("recipients")} y where y.${r("campaign")} = v_row.${c("id")} and y.${r("repliedAt")} is not null),
    'conversions', (select count(*) from ${t("conversions")} w where w.${v("campaign")} = v_row.${c("id")}),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w.${v("currency")} as currency, sum(w.${v("value")}) as total from ${t("conversions")} w
      where w.${v("campaign")} = v_row.${c("id")} and w.${v("currency")} is not null group by w.${v("currency")}) z), '{}'::jsonb)
  );
end;
$$;
${userGrant(`${fn("campaign_stats")}(uuid)`)}

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function ${fn("list_campaign_recipients")}(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = list_campaign_recipients.campaign;
  if v_row.${c("id")} is null or not ${ctx.scope.can(`v_row.${c("tenant")}`, n.read)} then
    ${fail("CAMPAIGN_NOT_FOUND", "No campaign you can read has this id", "P0002")}
  end if;
  return coalesce((
    select jsonb_agg(${recipientJson("y")} order by y.${r("id")})
    from (
      select z.* from ${t("recipients")} z
      where z.${r("campaign")} = v_row.${c("id")}
        and (list_campaign_recipients.status is null or z.${r("status")} = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z.${r("id")} > list_campaign_recipients.after)
      order by z.${r("id")}
      limit ${pageSize("list_campaign_recipients.max_count", 50, 500)}
    ) y
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_campaign_recipients")}(uuid, text, integer, uuid)`)}

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function ${fn("add_campaign_suppression")}(tenant ${ctx.idType}, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t("suppressions")};
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not ${ctx.scope.can("add_campaign_suppression.tenant", n.manage)} then
    ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.manage to suppress an address")}
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    ${fail("CAMPAIGN_INVALID", "address must be 1 to 320 characters", "22023")}
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    ${fail("CAMPAIGN_INVALID", "channel must be *, email, sms or whatsapp", "22023")}
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    ${fail("CAMPAIGN_INVALID", "reason must be unsubscribed, bounce, complaint or manual", "22023")}
  end if;
  insert into ${t("suppressions")} (${s("tenant")}, ${s("channel")}, ${s("address")}, ${s("reason")}, ${s("source")}, ${s("createdBy")})
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict (${s("tenant")}, ${s("channel")}, ${s("address")}) do nothing
  returning * into v_row;
  if v_row.${s("id")} is null then
    select * into v_row from ${t("suppressions")} x
    where x.${s("tenant")} = add_campaign_suppression.tenant and x.${s("channel")} = add_campaign_suppression.channel and x.${s("address")} = v_address;
  else
    ${suppressionRecord(ctx, n, "campaign_suppression.created", "v_row")}
  end if;
  return ${suppressionJson("v_row")};
end;
$$;
${userGrant(`${fn("add_campaign_suppression")}(${ctx.idType}, text, text, text, text)`)}

-- Lifts a suppression. Needs campaigns.manage.
create or replace function ${fn("remove_campaign_suppression")}(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("suppressions")};
begin
  select * into v_row from ${t("suppressions")} x where x.${s("id")} = remove_campaign_suppression.suppression for update;
  if v_row.${s("id")} is null then
    return false;
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${s("tenant")}`,
    read: n.read,
    write: n.manage,
    missing: "return false;",
    forbidden: fail(
      "CAMPAIGN_FORBIDDEN",
      "You need campaigns.manage to lift a suppression",
    ),
    service: "false",
  })}
  delete from ${t("suppressions")} x where x.${s("id")} = v_row.${s("id")};
  ${suppressionRecord(ctx, n, "campaign_suppression.deleted", "v_row")}
  return true;
end;
$$;
${userGrant(`${fn("remove_campaign_suppression")}(uuid)`)}

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function ${fn("list_campaign_suppressions")}(tenant ${ctx.idType}, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${ctx.scope.can("list_campaign_suppressions.tenant", n.read)} then
    ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.read to list suppressions")}
  end if;
  return coalesce((
    select jsonb_agg(${suppressionJson("y")} order by y.${s("createdAt")} desc, y.${s("id")} desc)
    from (
      select z.* from ${t("suppressions")} z
      where z.${s("tenant")} = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z.${s("channel")} = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z.${s("address")} = lower(btrim(list_campaign_suppressions.address)))
        and ${keysetBefore(`z.${s("createdAt")}`, `z.${s("id")}`, `(select w.${s("createdAt")} from ${t("suppressions")} w where w.${s("id")} = list_campaign_suppressions.after)`, "list_campaign_suppressions.after")}
      order by z.${s("createdAt")} desc, z.${s("id")} desc
      limit ${pageSize("list_campaign_suppressions.max_count", 50, 500)}
    ) y
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_campaign_suppressions")}(${ctx.idType}, text, integer, uuid, text)`)}

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function ${fn("claim_campaign_batch")}(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp ${t("campaigns")};
  v_rec ${t("recipients")};
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from ${t("campaigns")} x
    where x.${c("status")} in ('scheduled', 'sending')
      and coalesce(x.${c("scheduledAt")}, now()) <= now()
      and (claim_campaign_batch.campaign is null or x.${c("id")} = claim_campaign_batch.campaign)
    order by coalesce(x.${c("scheduledAt")}, x.${c("launchedAt")}), x.${c("id")}
    limit 25
    for update skip locked
  loop
    if v_camp.${c("status")} = 'scheduled' then
      update ${t("campaigns")} x set ${c("status")} = 'sending', ${c("updatedAt")} = now() where x.${c("id")} = v_camp.${c("id")};
    end if;
    v_budget := least(
      ${pageSize("claim_campaign_batch.max_count", 50, 500)},
      v_camp.${c("throttle")} - (
        select count(*) from ${t("recipients")} y
        where y.${r("campaign")} = v_camp.${c("id")} and y.${r("claimedAt")} > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from ${t("recipients")} y
        where y.${r("campaign")} = v_camp.${c("id")} and y.${r("status")} = 'queued'
        order by y.${r("id")}
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from ${t("suppressions")} z
          where z.${s("tenant")} = v_rec.${r("tenant")} and z.${s("address")} = v_rec.${r("address")}
            and z.${s("channel")} in ('*', v_camp.${c("channel")})
        ) then
          update ${t("recipients")} y set ${r("status")} = 'skipped', ${r("reason")} = 'suppressed', ${r("updatedAt")} = now()
          where y.${r("id")} = v_rec.${r("id")} returning * into v_rec;
          ${recipientRecord(ctx, n, "campaign_recipient.skipped", "v_rec", `v_camp.${c("channel")}`)}
          continue;
        end if;
${
  ctx.installed("consents")
    ? `        if v_camp.${c("consentPurpose")} is not null and ${ctx.of("consents").fn("consent_missing")}(v_rec.${r("tenant")}, v_rec.${r("subjectType")}, v_rec.${r("subjectId")}, v_camp.${c("consentPurpose")}) then
          update ${t("recipients")} y set ${r("status")} = 'skipped', ${r("reason")} = 'no_consent', ${r("updatedAt")} = now()
          where y.${r("id")} = v_rec.${r("id")} returning * into v_rec;
          ${recipientRecord(ctx, n, "campaign_recipient.skipped", "v_rec", `v_camp.${c("channel")}`)}
          continue;
        end if;
`
    : ""
}        update ${t("recipients")} y set ${r("status")} = 'sending', ${r("claimedAt")} = now(), ${r("updatedAt")} = now()
        where y.${r("id")} = v_rec.${r("id")} returning * into v_rec;
        v_out := v_out || jsonb_build_array(${recipientJson("v_rec")} || jsonb_build_object(
          'channel', v_camp.${c("channel")}, 'campaignKey', v_camp.${c("key")}, 'subjectLine', v_camp.${c("subjectLine")},
          'bodyText', v_camp.${c("bodyText")}, 'bodyHtml', v_camp.${c("bodyHtml")}, 'organizationId', v_camp.${c("tenant")},
          'variables', v_rec.${r("variables")}));
      end loop;
    end if;
    ${settle}(v_camp.${c("id")});
  end loop;
  return v_out;
end;
$$;
${serviceGrant(`${fn("claim_campaign_batch")}(uuid, integer)`)}

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function ${fn("record_campaign_delivery")}(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec ${t("recipients")};
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    ${fail("CAMPAIGN_INVALID", "status must be sent or failed", "22023")}
  end if;
  update ${t("recipients")} y set
    ${r("status")} = record_campaign_delivery.status,
    ${r("provider")} = record_campaign_delivery.provider,
    ${r("providerMessageId")} = record_campaign_delivery.provider_message_id,
    ${r("error")} = left(record_campaign_delivery.error, 2000),
    ${r("sentAt")} = case when record_campaign_delivery.status = 'sent' then now() end,
    ${r("updatedAt")} = now()
  where y.${r("id")} = record_campaign_delivery.recipient and y.${r("status")} = 'sending'
  returning * into v_rec;
  if v_rec.${r("id")} is null then
    return null;
  end if;
  ${settle}(v_rec.${r("campaign")});
  return ${recipientJson("v_rec")};
end;
$$;
${serviceGrant(`${fn("record_campaign_delivery")}(uuid, text, text, text, text)`)}

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function ${fn("record_campaign_feedback")}(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec ${t("recipients")};
  v_camp ${t("campaigns")};
  v_supp ${t("suppressions")};
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    ${fail("CAMPAIGN_INVALID", "kind must be bounce, complaint, unsubscribe, open, click or reply", "22023")}
  end if;
  select * into v_rec from ${t("recipients")} y
  where y.${r("provider")} = record_campaign_feedback.provider and y.${r("providerMessageId")} = record_campaign_feedback.message_id
  order by y.${r("sentAt")} desc nulls last limit 1 for update;
  if v_rec.${r("id")} is null then
    return null;
  end if;
  select * into v_camp from ${t("campaigns")} x where x.${c("id")} = v_rec.${r("campaign")};
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update ${t("recipients")} y set
      ${r("openedAt")} = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y.${r("openedAt")}, now()) else y.${r("openedAt")} end,
      ${r("clickedAt")} = case when record_campaign_feedback.kind = 'click' then coalesce(y.${r("clickedAt")}, now()) else y.${r("clickedAt")} end,
      ${r("repliedAt")} = case when record_campaign_feedback.kind = 'reply' then coalesce(y.${r("repliedAt")}, now()) else y.${r("repliedAt")} end,
      ${r("updatedAt")} = now()
    where y.${r("id")} = v_rec.${r("id")}
    returning * into v_rec;
    return ${recipientJson("v_rec")};
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update ${t("recipients")} y set ${r("status")} = v_status, ${r("reason")} = v_reason, ${r("updatedAt")} = now()
  where y.${r("id")} = v_rec.${r("id")}
  returning * into v_rec;
  if v_rec.${r("address")} is not null then
    insert into ${t("suppressions")} (${s("tenant")}, ${s("channel")}, ${s("address")}, ${s("reason")}, ${s("source")}, ${s("campaign")}, ${s("detail")})
    values (v_rec.${r("tenant")}, case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp.${c("channel")} end, v_rec.${r("address")}, v_reason, 'provider:' || record_campaign_feedback.provider, v_camp.${c("id")}, coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict (${s("tenant")}, ${s("channel")}, ${s("address")}) do nothing
    returning * into v_supp;
    if v_supp.${s("id")} is not null then
      ${suppressionRecord(ctx, n, "campaign_suppression.created", "v_supp")}
    end if;
  end if;
  if v_status = 'bounced' then
    ${recipientRecord(ctx, n, "campaign_recipient.bounced", "v_rec", `v_camp.${c("channel")}`)}
  elsif v_status = 'complained' then
    ${recipientRecord(ctx, n, "campaign_recipient.complained", "v_rec", `v_camp.${c("channel")}`)}
  else
    ${recipientRecord(ctx, n, "campaign_recipient.unsubscribed", "v_rec", `v_camp.${c("channel")}`)}
  end if;
  return ${recipientJson("v_rec")};
end;
$$;
${serviceGrant(`${fn("record_campaign_feedback")}(text, text, text, jsonb)`)}

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function ${fn("unsubscribe_campaign_address")}(tenant ${ctx.idType}, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t("suppressions")};
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    ${fail("CAMPAIGN_INVALID", "address must be 1 to 320 characters", "22023")}
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    ${fail("CAMPAIGN_INVALID", "channel must be *, email, sms or whatsapp", "22023")}
  end if;
  insert into ${t("suppressions")} (${s("tenant")}, ${s("channel")}, ${s("address")}, ${s("reason")}, ${s("source")}, ${s("campaign")})
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict (${s("tenant")}, ${s("channel")}, ${s("address")}) do nothing
  returning * into v_row;
  if v_row.${s("id")} is null then
    select * into v_row from ${t("suppressions")} x
    where x.${s("tenant")} = unsubscribe_campaign_address.tenant and x.${s("channel")} = unsubscribe_campaign_address.channel and x.${s("address")} = v_address;
  else
    ${suppressionRecord(ctx, n, "campaign_suppression.created", "v_row")}
  end if;
  return ${suppressionJson("v_row")};
end;
$$;
${serviceGrant(`${fn("unsubscribe_campaign_address")}(${ctx.idType}, text, text, uuid, text)`)}

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function ${fn("record_campaign_conversion")}(tenant ${ctx.idType}, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec ${t("recipients")};
  v_row ${t("conversions")};
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("record_campaign_conversion.tenant", n.write)}) then
    ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.write to record a conversion")}
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    ${fail("CAMPAIGN_INVALID", "value and currency go together", "22023")}
  end if;
  select y.* into v_rec from ${t("recipients")} y
  join ${t("campaigns")} x on x.${c("id")} = y.${r("campaign")}
  where y.${r("tenant")} = record_campaign_conversion.tenant
    and y.${r("subjectType")} = record_campaign_conversion.subject_type
    and y.${r("subjectId")} = record_campaign_conversion.subject_id
    and y.${r("sentAt")} is not null
    and y.${r("sentAt")} >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x.${c("key")} = record_campaign_conversion.campaign_key)
  order by y.${r("sentAt")} desc, y.${r("id")} desc
  limit 1;
  if v_rec.${r("id")} is null then
    return null;
  end if;
  insert into ${t("conversions")} (${v("campaign")}, ${v("recipient")}, ${v("tenant")}, ${v("subjectType")}, ${v("subjectId")}, ${v("reference")}, ${v("value")}, ${v("currency")}, ${v("detail")})
  values (v_rec.${r("campaign")}, v_rec.${r("id")}, v_rec.${r("tenant")}, v_rec.${r("subjectType")}, v_rec.${r("subjectId")}, record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict (${v("campaign")}, ${v("reference")}) where ${v("reference")} is not null do nothing
  returning * into v_row;
  if v_row.${v("id")} is null then
    select * into v_row from ${t("conversions")} w
    where w.${v("campaign")} = v_rec.${r("campaign")} and w.${v("reference")} = record_campaign_conversion.reference;
  else
    ${ctx.record({
      type: "campaign_conversion.recorded",
      payload: `jsonb_build_object('organizationId', v_row.${v("tenant")}, 'id', v_row.${v("id")}, 'campaignId', v_row.${v("campaign")}, 'recipientId', v_row.${v("recipient")}, 'subjectType', v_row.${v("subjectType")}, 'subjectId', v_row.${v("subjectId")}, 'value', v_row.${v("value")}, 'currency', v_row.${v("currency")})`,
      subject: `'campaigns/' || v_row.${v("campaign")}::text`,
      tenant: `v_row.${v("tenant")}::text`,
      key: `'campaign_conversion.recorded:' || v_row.${v("id")}::text`,
      audit: false,
    })}
  end if;
  return jsonb_build_object('id', v_row.${v("id")}, ${campaignId}, v_row.${v("campaign")}, 'recipientId', v_row.${v("recipient")}, 'subjectType', v_row.${v("subjectType")}, 'subjectId', v_row.${v("subjectId")}, 'reference', v_row.${v("reference")}, 'value', v_row.${v("value")}, 'currency', v_row.${v("currency")}, 'occurredAt', v_row.${v("occurredAt")});
end;
$$;
${userGrant(`${fn("record_campaign_conversion")}(${ctx.idType}, text, text, text, bigint, text, text, integer, jsonb)`)}
`;
}
