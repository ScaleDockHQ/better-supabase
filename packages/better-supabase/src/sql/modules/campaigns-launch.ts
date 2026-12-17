import type { BlockSqlContext } from "../context.ts";
import type { CampaignNames } from "./campaigns-names.ts";

import { sqlString } from "../../core/template.ts";
import { recordGuard } from "../record-guard.ts";
import {
  conflict,
  fail,
  pageSize,
  raise,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { policyOf, policySnapshot } from "./approvals-policies.ts";
import { CAMPAIGN_LAUNCH_ACTION } from "./campaigns-names.ts";

/** Test messages one campaign may send in an hour. */
const TEST_SENDS_PER_CAMPAIGN = 20;

/** Test messages one organization may send in an hour. */
const TEST_SENDS_PER_TENANT = 100;

/** What the launch functions share with the rest of the campaign SQL. */
export interface CampaignLaunchKit {
  /** The `campaignId` payload key, quoted, as entity renames leave it. */
  readonly campaignId: string;
  readonly campaignJson: (row: string) => string;
  /** Raises the not-found error of a campaign. */
  readonly campaignMissing: string;
  /** The read and campaigns.send guard over `v_row`. */
  readonly campaignGuard: (message: string) => string;
  /** `perform campaign_settle`. */
  readonly settle: string;
  /** Records `campaign.launched` for `v_row`. */
  readonly launched: string;
}

/**
 * The audience rows of the campaign in `v_row` with segment subject type
 * `v_type`, one `return query` branch per subject type: the record, its address
 * on the campaign's channel, its merge values and why it would be held back.
 */
function audienceBranches(ctx: BlockSqlContext, n: CampaignNames): string {
  const unknown = fail(
    "CAMPAIGN_AUDIENCE_UNKNOWN",
    "No campaign audience is configured for the segment's subject type; set blocks.campaigns.options.addresses",
    "22023",
  );

  if (n.audiences.length === 0) {
    return unknown;
  }

  const consent = ctx.installed("consents")
    ? `
        when v_row.${n.c("consentPurpose")} is not null and ${ctx.of("consents").fn("consent_missing")}(v_row.${n.c("tenant")}, v_type, m.subject_id, v_row.${n.c("consentPurpose")}) then 'no_consent'`
    : "";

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
    return query
    select m.subject_id::text, a.address, jsonb_build_object(${variables}),
      case
        when a.address is null then 'no_address'
        when exists (
          select 1 from ${n.t("suppressions")} z
          where z.${n.s("tenant")} = v_row.${n.c("tenant")} and z.${n.s("address")} = a.address
            and z.${n.s("channel")} in ('*', v_row.${n.c("channel")})
        ) then 'suppressed'${consent}
      end
    from (
      select y.${n.segments.col("members", "subjectId")} as subject_id
      from ${n.segments.table("members")} y
      where y.${n.segments.col("members", "segment")} = v_row.${n.c("segment")}
    ) m
    join ${subject.qualified} s on s.${subject.id}::text = m.subject_id and ${ctx.scope.eq(`s.${subject.tenant ?? ""}`, `v_row.${n.c("tenant")}`)}
    cross join lateral (select case v_row.${n.c("channel")}
            ${address}
            end as address) a;`;
  };

  return `${n.audiences.map(branch).join("\n  els")}
  else
    ${unknown}
  end if;`;
}

/** A hash of what an approval of a campaign's launch covers, for row `row`. */
const launchFingerprint = (n: CampaignNames, row: string): string =>
  `md5(jsonb_build_array(${row}.${n.c("channel")}, ${row}.${n.c("segment")}, ${row}.${n.c("subjectLine")}, ${row}.${n.c("bodyText")}, ${row}.${n.c("bodyHtml")}, ${row}.${n.c("templateId")}, ${row}.${n.c("consentPurpose")})::text)`;

/** The default policy of a launch approval: a holder of campaigns.manage. */
function launchPolicy(ctx: BlockSqlContext, n: CampaignNames): string {
  return policySnapshot(
    policyOf(
      ctx.naming.rename("campaign"),
      CAMPAIGN_LAUNCH_ACTION,
      { steps: [{ approvers: { permission: n.manage } }] },
      "blocks.campaigns",
    ),
  );
}

/**
 * The approval gate of `launch_campaign` over `v_row`: the latest launch
 * request of the campaign must be approved, for the campaign as it is now.
 */
function launchGate(ctx: BlockSqlContext, n: CampaignNames): string {
  const approvals = n.approvals;

  if (approvals === undefined) {
    return "";
  }

  const q = (column: string): string => approvals.col("requests", column);
  const payload = approvals.has("requests", "payload");

  return `
  select q.${q("status")}::text${payload ? `, q.${q("payload")}` : ""} into v_approval${payload ? ", v_payload" : ""}
  from ${approvals.table("requests")} q
  where q.${q("subjectType")} = ${sqlString(ctx.naming.rename("campaign"))} and q.${q("subjectId")} = v_row.${n.c("id")}::text
    and q.${q("action")} = ${sqlString(CAMPAIGN_LAUNCH_ACTION)}
  order by q.${q("createdAt")} desc
  limit 1;
  if v_approval = 'pending' then
    ${conflict("CAMPAIGN_APPROVAL_PENDING", "The launch of this campaign waits for its approval")}
  end if;
  if v_approval is distinct from 'approved' then
    ${conflict("CAMPAIGN_APPROVAL_REQUIRED", "Launching this campaign needs an approved request; ask for one with request_campaign_launch_approval")}
  end if;${
    payload
      ? `
  if v_payload ->> 'fingerprint' is distinct from ${launchFingerprint(n, "v_row")} then
    ${conflict("CAMPAIGN_APPROVAL_STALE", "The campaign changed after its launch was approved; ask for approval again")}
  end if;`
      : ""
  }`;
}

/**
 * The audience function, launch with its confirmed count and approval gate, the
 * audience preview, test sends and the launch approval request.
 */
export function campaignLaunchFunctions(
  ctx: BlockSqlContext,
  n: CampaignNames,
  kit: CampaignLaunchKit,
): string {
  const { fn, t, c, r, x } = n;

  const { campaignId, campaignJson, campaignMissing, campaignGuard, settle } =
    kit;

  return `
-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function ${fn("campaign_audience")}(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t("campaigns")};
  v_type text;
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = campaign_audience.campaign;
  if v_row.${c("id")} is null or v_row.${c("segment")} is null then
    return;
  end if;
  select x.${n.segments.col("segments", "subjectType")} into v_type from ${n.segments.table("segments")} x
  where x.${n.segments.col("segments", "id")} = v_row.${c("segment")};
  if v_type is null then
    return;
  end if;
  ${audienceBranches(ctx, n)}
end;
$$;
revoke execute on function ${fn("campaign_audience")}(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.
drop function if exists ${fn("launch_campaign")}(uuid, timestamptz);
create or replace function ${fn("launch_campaign")}(campaign uuid, at timestamptz default null, confirmed_count integer default null)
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
  v_reachable integer;${
    n.approvals === undefined
      ? ""
      : `
  v_approval text;
  v_payload jsonb;`
  }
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
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    ${fail("CAMPAIGN_INVALID", "confirmed_count must be zero or more", "22023")}
  end if;${launchGate(ctx, n)}
  perform ${n.segments.fn("evaluate_segment")}(v_row.${c("segment")});
  select x.${n.segments.col("segments", "subjectType")} into v_type from ${n.segments.table("segments")} x
  where x.${n.segments.col("segments", "id")} = v_row.${c("segment")};
  if v_type is null then
    ${fail("CAMPAIGN_AUDIENCE_MISSING", "The campaign's segment no longer exists", "22023")}
  end if;
  with a as materialized (
    select * from ${fn("campaign_audience")}(v_row.${c("id")})
  ), added as (
    insert into ${t("recipients")} (${r("campaign")}, ${r("tenant")}, ${r("subjectType")}, ${r("subjectId")}, ${r("address")}, ${r("variables")}, ${r("status")}, ${r("reason")})
    select v_row.${c("id")}, v_row.${c("tenant")}, v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    ${raise("The audience has % recipients now, more than the % you confirmed; preview it again", "PT409", "CAMPAIGN_AUDIENCE_CHANGED", "v_reachable", "launch_campaign.confirmed_count")}
  end if;
  select count(*) into v_count from ${t("recipients")} y
  where y.${r("campaign")} = v_row.${c("id")} and y.${r("status")} = 'queued';
  v_when := coalesce(launch_campaign.at, v_row.${c("scheduledAt")}, now());
  update ${t("campaigns")} x set
    ${c("status")} = case when v_when > now() then 'scheduled' else 'sending' end,
    ${c("subjectType")} = v_type, ${c("scheduledAt")} = v_when, ${c("launchedAt")} = now(),
    ${c("recipientCount")} = v_count, ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${kit.launched}
  ${settle}(v_row.${c("id")});
  return ${campaignJson("v_row")};
end;
$$;
${userGrant(`${fn("launch_campaign")}(uuid, timestamptz, integer)`)}

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function ${fn("preview_campaign_audience")}(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
  v_type text;
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = preview_campaign_audience.campaign;
  if v_row.${c("id")} is null then
    ${campaignMissing}
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${c("tenant")}`,
    read: n.read,
    missing: campaignMissing,
    forbidden: campaignMissing,
    service: SERVICE_CALLER,
  })}
  if coalesce(preview_campaign_audience.refresh, false) and v_row.${c("segment")} is not null then
    if not (${SERVICE_CALLER} or ${ctx.scope.can(`v_row.${c("tenant")}`, n.send)}) then
      ${fail("CAMPAIGN_FORBIDDEN", "You need campaigns.send to refresh a campaign's audience")}
    end if;
    perform ${n.segments.fn("evaluate_segment")}(v_row.${c("segment")});
  end if;
  select x.${n.segments.col("segments", "subjectType")} into v_type from ${n.segments.table("segments")} x
  where x.${n.segments.col("segments", "id")} = v_row.${c("segment")};
  return (
    with a as materialized (
      select * from ${fn("campaign_audience")}(v_row.${c("id")})
    )
    select jsonb_build_object(
      ${campaignId}, v_row.${c("id")},
      'segmentId', v_row.${c("segment")},
      'subjectType', v_type,
      'channel', v_row.${c("channel")},
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit ${pageSize("preview_campaign_audience.sample_size", 5, 20, 0)}) z), '[]'::jsonb)
    )
  );
end;
$$;
${userGrant(`${fn("preview_campaign_audience")}(uuid, integer, boolean)`)}

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's ${String(TEST_SENDS_PER_CAMPAIGN)} test messages an hour
-- and the organization's ${String(TEST_SENDS_PER_TENANT)} (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function ${fn("claim_campaign_test_send")}(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = claim_campaign_test_send.campaign for update;
  if v_row.${c("id")} is null then
    ${campaignMissing}
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${c("tenant")}`,
    read: n.read,
    write: n.write,
    missing: campaignMissing,
    forbidden: fail(
      "CAMPAIGN_FORBIDDEN",
      "You need campaigns.write to send a test",
    ),
    service: SERVICE_CALLER,
  })}
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row.${c("channel")} = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      ${fail("CAMPAIGN_TEST_NO_ADDRESS", "Pass the addresses to send the test to; your account has no address on this channel", "22023")}
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    ${fail("CAMPAIGN_INVALID", "A test goes to at most 5 addresses", "22023")}
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    ${fail("CAMPAIGN_INVALID", "An address has at most 320 characters", "22023")}
  end if;
  select count(*) into v_used from ${t("testSends")} y
  where y.${x("campaign")} = v_row.${c("id")} and y.${x("createdAt")} > now() - interval '1 hour';
  select count(*) into v_tenant_used from ${t("testSends")} y
  where y.${x("tenant")} = v_row.${c("tenant")} and y.${x("createdAt")} > now() - interval '1 hour';
  if v_used + cardinality(v_to) > ${String(TEST_SENDS_PER_CAMPAIGN)} or v_tenant_used + cardinality(v_to) > ${String(TEST_SENDS_PER_TENANT)} then
    select greatest(1, ceil(extract(epoch from min(y.${x("createdAt")}) + interval '1 hour' - now())))::integer into v_retry
    from ${t("testSends")} y
    where y.${x("tenant")} = v_row.${c("tenant")} and y.${x("createdAt")} > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into ${t("testSends")} (${x("campaign")}, ${x("tenant")}, ${x("address")}, ${x("sentBy")})
  select v_row.${c("id")}, v_row.${c("tenant")}, e, auth.uid() from unnest(v_to) e;
  ${ctx.record({
    type: "campaign.test_sent",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'key', v_row.${c("key")}, 'name', v_row.${c("name")}, 'channel', v_row.${c("channel")}, 'status', v_row.${c("status")}, 'segmentId', v_row.${c("segment")}, 'subjectType', v_row.${c("subjectType")}, 'addressCount', cardinality(v_to))`,
    subject: `'campaigns/' || v_row.${c("id")}::text`,
    tenant: `v_row.${c("tenant")}::text`,
    audit: {
      category: "data",
      targetType: "campaign",
      recordId: `v_row.${c("id")}::text`,
      targetLabel: `v_row.${c("name")}`,
    },
  })}
  return jsonb_build_object(
    ${campaignId}, v_row.${c("id")}, 'campaignKey', v_row.${c("key")}, 'organizationId', v_row.${c("tenant")},
    'channel', v_row.${c("channel")}, 'subjectLine', v_row.${c("subjectLine")}, 'bodyText', v_row.${c("bodyText")},
    'bodyHtml', v_row.${c("bodyHtml")}, 'addresses', to_jsonb(v_to));
end;
$$;
${userGrant(`${fn("claim_campaign_test_send")}(uuid, text[])`)}

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function ${fn("request_campaign_launch_approval")}(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("campaigns")};${
    n.approvals === undefined
      ? ""
      : `
  v_payload jsonb;`
  }
begin
  select * into v_row from ${t("campaigns")} x where x.${c("id")} = request_campaign_launch_approval.campaign for update;
  if v_row.${c("id")} is null then
    ${campaignMissing}
  end if;
  ${campaignGuard("You need campaigns.send to ask for a launch approval")}
  if v_row.${c("status")} <> 'draft' then
    ${fail("CAMPAIGN_STATE", "Only a draft campaign can ask for a launch approval", "55000")}
  end if;
${
  n.approvals === undefined
    ? `  ${fail("CAMPAIGN_APPROVAL_NOT_REQUIRED", "Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block", "22023")}`
    : `  v_payload := jsonb_build_object(
    ${campaignId}, v_row.${c("id")}, 'name', v_row.${c("name")}, 'channel', v_row.${c("channel")},
    'segmentId', v_row.${c("segment")},
    'audience', (select count(*) from ${fn("campaign_audience")}(v_row.${c("id")}) a where a.reason is null),
    'confirmedCount', request_campaign_launch_approval.confirmed_count,
    'fingerprint', ${launchFingerprint(n, "v_row")});
  return ${n.approvals.fn("open_approval")}(
    v_row.${c("tenant")}, ${sqlString(ctx.naming.rename("campaign"))}, v_row.${c("id")}::text, ${sqlString(CAMPAIGN_LAUNCH_ACTION)},
    coalesce(${n.approvals.fn("approval_effective_policy")}(v_row.${c("tenant")}, ${sqlString(ctx.naming.rename("campaign"))}, ${sqlString(CAMPAIGN_LAUNCH_ACTION)}, v_payload), ${sqlString(launchPolicy(ctx, n))}::jsonb),
    request_campaign_launch_approval.reason, v_payload
  );`
}
end;
$$;
${userGrant(`${fn("request_campaign_launch_approval")}(uuid, integer, text)`)}

`;
}
