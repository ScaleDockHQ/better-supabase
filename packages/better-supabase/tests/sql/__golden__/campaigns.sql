-- ==== alone: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:82c423f2a9229df63695613c321276bf01b89013408dbf5a4a48e7bd516c14f0
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
create table "better_supabase"."campaigns" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200),
  "channel" text not null constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp')),
  "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null,
  "subject_type" text,
  "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998),
  "body_text" text not null constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000),
  "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000),
  "template_id" uuid,
  "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000),
  "scheduled_at" timestamptz,
  "launched_at" timestamptz,
  "completed_at" timestamptz,
  "recipient_count" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);
create index campaigns_status_idx on "better_supabase"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index campaigns_segment_idx on "better_supabase"."campaigns" ("segment_id") where "segment_id" is not null;
create index campaigns_created_by_idx on "better_supabase"."campaigns" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaigns" enable row level security;
revoke all on "better_supabase"."campaigns" from public, anon, authenticated;
grant select on "better_supabase"."campaigns" to authenticated;
grant all on "better_supabase"."campaigns" to service_role;
create table "better_supabase"."campaign_recipients" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "address" text,
  "variables" jsonb not null default '{}'::jsonb,
  "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200),
  "provider" text,
  "provider_message_id" text,
  "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000),
  "claimed_at" timestamptz,
  "sent_at" timestamptz,
  "opened_at" timestamptz,
  "clicked_at" timestamptz,
  "replied_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("campaign_id", "subject_type", "subject_id")
);
create index campaign_recipients_queue_idx on "better_supabase"."campaign_recipients" ("campaign_id", "status", "id");
create index campaign_recipients_message_idx on "better_supabase"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index campaign_recipients_subject_idx on "better_supabase"."campaign_recipients" ("tenant_id", "subject_type", "subject_id", "sent_at" desc);
create index campaign_recipients_address_idx on "better_supabase"."campaign_recipients" ("tenant_id", "address");
create index campaign_recipients_sending_idx on "better_supabase"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "better_supabase"."campaign_recipients" enable row level security;
revoke all on "better_supabase"."campaign_recipients" from public, anon, authenticated;
grant select on "better_supabase"."campaign_recipients" to authenticated;
grant all on "better_supabase"."campaign_recipients" to service_role;
create table "better_supabase"."campaign_suppressions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp')),
  "address" text not null constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320),
  "reason" text not null constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100),
  "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete set null,
  "detail" jsonb not null default '{}'::jsonb,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "channel", "address")
);
create index campaign_suppressions_campaign_idx on "better_supabase"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index campaign_suppressions_created_by_idx on "better_supabase"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaign_suppressions" enable row level security;
revoke all on "better_supabase"."campaign_suppressions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_suppressions" to authenticated;
grant all on "better_supabase"."campaign_suppressions" to service_role;
create table "better_supabase"."campaign_conversions" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "recipient_id" uuid not null references "better_supabase"."campaign_recipients" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200),
  "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0),
  "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_at" timestamptz not null default now(),
  "detail" jsonb not null default '{}'::jsonb,
  constraint bsb_campaign_conversions_check check (("value" is null) = ("currency" is null))
);
create unique index "bsb_campaign_conversions_reference_key" on "better_supabase"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index campaign_conversions_recipient_idx on "better_supabase"."campaign_conversions" ("recipient_id");
alter table "better_supabase"."campaign_conversions" enable row level security;
revoke all on "better_supabase"."campaign_conversions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_conversions" to authenticated;
grant all on "better_supabase"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table "better_supabase"."campaign_test_sends" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "address" text not null constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320),
  "sent_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index campaign_test_sends_campaign_idx on "better_supabase"."campaign_test_sends" ("campaign_id", "created_at");
create index campaign_test_sends_tenant_idx on "better_supabase"."campaign_test_sends" ("tenant_id", "created_at");
create index campaign_test_sends_sent_by_idx on "better_supabase"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "better_supabase"."campaign_test_sends" enable row level security;
revoke all on "better_supabase"."campaign_test_sends" from public, anon, authenticated;
grant select on "better_supabase"."campaign_test_sends" to authenticated;
grant all on "better_supabase"."campaign_test_sends" to service_role;
create policy bsb_campaigns_read on "better_supabase"."campaigns"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_recipients_read on "better_supabase"."campaign_recipients"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_read on "better_supabase"."campaign_suppressions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_conversions_read on "better_supabase"."campaign_conversions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_read on "better_supabase"."campaign_test_sends"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "better_supabase"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."campaigns";
  v_row "better_supabase"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."campaigns" x
    where x."id" = v_id and x."tenant_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."tenant_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."campaigns" ("tenant_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."tenant_id", 'campaigns.read'), false)
$$;
revoke execute on function "better_supabase"."get_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "better_supabase"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "better_supabase"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  update "better_supabase"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "better_supabase"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "better_supabase"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "better_supabase"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "better_supabase"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  null;
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "better_supabase"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "better_supabase"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "better_supabase"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "better_supabase"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "better_supabase"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "better_supabase"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."campaign_stats"(uuid) from public, anon;
grant execute on function "better_supabase"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "better_supabase"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "better_supabase"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "better_supabase"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "better_supabase"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "better_supabase"."campaign_suppressions" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "better_supabase"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "better_supabase"."campaign_suppressions" z
      where z."tenant_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "better_supabase"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "better_supabase"."campaigns";
  v_rec "better_supabase"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "better_supabase"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "better_supabase"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "better_supabase"."campaign_suppressions" z
          where z."tenant_id" = v_rec."tenant_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          null;
          continue;
        end if;
        update "better_supabase"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."tenant_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "better_supabase"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "better_supabase"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "better_supabase"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "better_supabase"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "better_supabase"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "better_supabase"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_camp "better_supabase"."campaigns";
  v_supp "better_supabase"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "better_supabase"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "better_supabase"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "better_supabase"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "better_supabase"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."tenant_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("tenant_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      null;
    end if;
  end if;
  if v_status = 'bounced' then
    null;
  elsif v_status = 'complained' then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "better_supabase"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "better_supabase"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_row "better_supabase"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "better_supabase"."campaign_recipients" y
  join "better_supabase"."campaigns" x on x."id" = y."campaign_id"
  where y."tenant_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "better_supabase"."campaign_conversions" ("campaign_id", "recipient_id", "tenant_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."campaigns" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaigns" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaigns" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaigns" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_recipients" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_recipients" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_recipients" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_recipients" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_suppressions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_suppressions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_suppressions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_suppressions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_conversions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_conversions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_conversions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_conversions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_test_sends" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_test_sends" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_test_sends" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_test_sends" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "campaign_conversions_tenant_idx" on "better_supabase"."campaign_conversions" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:c546b1c245ea302886e98794c6df0e486119ddd67c1c2074a438b59fec9a22be
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
create table "better_supabase"."campaigns" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200),
  "channel" text not null constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp')),
  "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null,
  "subject_type" text,
  "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998),
  "body_text" text not null constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000),
  "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000),
  "template_id" uuid,
  "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000),
  "scheduled_at" timestamptz,
  "launched_at" timestamptz,
  "completed_at" timestamptz,
  "recipient_count" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);
create index campaigns_status_idx on "better_supabase"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index campaigns_segment_idx on "better_supabase"."campaigns" ("segment_id") where "segment_id" is not null;
create index campaigns_created_by_idx on "better_supabase"."campaigns" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaigns" enable row level security;
revoke all on "better_supabase"."campaigns" from public, anon, authenticated;
grant select on "better_supabase"."campaigns" to authenticated;
grant all on "better_supabase"."campaigns" to service_role;
create table "better_supabase"."campaign_recipients" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "address" text,
  "variables" jsonb not null default '{}'::jsonb,
  "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200),
  "provider" text,
  "provider_message_id" text,
  "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000),
  "claimed_at" timestamptz,
  "sent_at" timestamptz,
  "opened_at" timestamptz,
  "clicked_at" timestamptz,
  "replied_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("campaign_id", "subject_type", "subject_id")
);
create index campaign_recipients_queue_idx on "better_supabase"."campaign_recipients" ("campaign_id", "status", "id");
create index campaign_recipients_message_idx on "better_supabase"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index campaign_recipients_subject_idx on "better_supabase"."campaign_recipients" ("tenant_id", "subject_type", "subject_id", "sent_at" desc);
create index campaign_recipients_address_idx on "better_supabase"."campaign_recipients" ("tenant_id", "address");
create index campaign_recipients_sending_idx on "better_supabase"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "better_supabase"."campaign_recipients" enable row level security;
revoke all on "better_supabase"."campaign_recipients" from public, anon, authenticated;
grant select on "better_supabase"."campaign_recipients" to authenticated;
grant all on "better_supabase"."campaign_recipients" to service_role;
create table "better_supabase"."campaign_suppressions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp')),
  "address" text not null constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320),
  "reason" text not null constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100),
  "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete set null,
  "detail" jsonb not null default '{}'::jsonb,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "channel", "address")
);
create index campaign_suppressions_campaign_idx on "better_supabase"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index campaign_suppressions_created_by_idx on "better_supabase"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaign_suppressions" enable row level security;
revoke all on "better_supabase"."campaign_suppressions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_suppressions" to authenticated;
grant all on "better_supabase"."campaign_suppressions" to service_role;
create table "better_supabase"."campaign_conversions" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "recipient_id" uuid not null references "better_supabase"."campaign_recipients" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200),
  "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0),
  "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_at" timestamptz not null default now(),
  "detail" jsonb not null default '{}'::jsonb,
  constraint bsb_campaign_conversions_check check (("value" is null) = ("currency" is null))
);
create unique index "bsb_campaign_conversions_reference_key" on "better_supabase"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index campaign_conversions_recipient_idx on "better_supabase"."campaign_conversions" ("recipient_id");
alter table "better_supabase"."campaign_conversions" enable row level security;
revoke all on "better_supabase"."campaign_conversions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_conversions" to authenticated;
grant all on "better_supabase"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table "better_supabase"."campaign_test_sends" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "address" text not null constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320),
  "sent_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index campaign_test_sends_campaign_idx on "better_supabase"."campaign_test_sends" ("campaign_id", "created_at");
create index campaign_test_sends_tenant_idx on "better_supabase"."campaign_test_sends" ("tenant_id", "created_at");
create index campaign_test_sends_sent_by_idx on "better_supabase"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "better_supabase"."campaign_test_sends" enable row level security;
revoke all on "better_supabase"."campaign_test_sends" from public, anon, authenticated;
grant select on "better_supabase"."campaign_test_sends" to authenticated;
grant all on "better_supabase"."campaign_test_sends" to service_role;
create policy bsb_campaigns_read on "better_supabase"."campaigns"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_recipients_read on "better_supabase"."campaign_recipients"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_read on "better_supabase"."campaign_suppressions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_conversions_read on "better_supabase"."campaign_conversions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_read on "better_supabase"."campaign_test_sends"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "better_supabase"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."campaigns";
  v_row "better_supabase"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."campaigns" x
    where x."id" = v_id and x."tenant_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."tenant_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."campaigns" ("tenant_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    perform "better_supabase".emit_event(
    'campaign.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  perform better_supabase.audit_event(
    event_type => 'campaign.created',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type")
  );
  else
    perform "better_supabase".emit_event(
    'campaign.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  perform better_supabase.audit_event(
    event_type => 'campaign.updated',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."tenant_id", 'campaigns.read'), false)
$$;
revoke execute on function "better_supabase"."get_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "better_supabase"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "better_supabase"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  update "better_supabase"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    perform "better_supabase".emit_event(
    'campaign.sent',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    'campaign.sent:' || v_row."id"::text,
    'better-supabase/campaigns'
  );
  end if;
end;
$$;
revoke execute on function "better_supabase"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "better_supabase"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "better_supabase"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'campaign.launched',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  perform better_supabase.audit_event(
    event_type => 'campaign.launched',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type")
  );
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "better_supabase"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "better_supabase"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  perform "better_supabase".emit_event(
    'campaign.test_sent',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'addressCount', cardinality(v_to)),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  perform better_supabase.audit_event(
    event_type => 'campaign.test_sent',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'addressCount', cardinality(v_to))
  );
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "better_supabase"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "better_supabase"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "better_supabase"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'campaign.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"),
    'campaigns/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  perform better_supabase.audit_event(
    event_type => 'campaign.cancelled',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "better_supabase"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "better_supabase"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "better_supabase"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."campaign_stats"(uuid) from public, anon;
grant execute on function "better_supabase"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "better_supabase"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "better_supabase"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "better_supabase"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    perform "better_supabase".emit_event(
    'campaign_suppression.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'channel', v_row."channel", 'reason', v_row."reason", 'source', v_row."source"),
    'campaign-suppressions/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "better_supabase"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "better_supabase"."campaign_suppressions" x where x."id" = v_row."id";
  perform "better_supabase".emit_event(
    'campaign_suppression.deleted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'channel', v_row."channel", 'reason', v_row."reason", 'source', v_row."source"),
    'campaign-suppressions/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "better_supabase"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "better_supabase"."campaign_suppressions" z
      where z."tenant_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "better_supabase"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "better_supabase"."campaigns";
  v_rec "better_supabase"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "better_supabase"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "better_supabase"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "better_supabase"."campaign_suppressions" z
          where z."tenant_id" = v_rec."tenant_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          perform "better_supabase".emit_event(
    'campaign_recipient.skipped',
    jsonb_build_object('organizationId', v_rec."tenant_id", 'id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'channel', v_camp."channel", 'reason', v_rec."reason"),
    'campaigns/' || v_rec."campaign_id"::text,
    (v_rec."tenant_id"::text)::text,
    'campaign_recipient.skipped:' || v_rec."id"::text,
    'better-supabase/campaigns'
  );
          continue;
        end if;
        if v_camp."consent_purpose" is not null and "better_supabase"."consent_missing"(v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", v_camp."consent_purpose") then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'no_consent', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          perform "better_supabase".emit_event(
    'campaign_recipient.skipped',
    jsonb_build_object('organizationId', v_rec."tenant_id", 'id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'channel', v_camp."channel", 'reason', v_rec."reason"),
    'campaigns/' || v_rec."campaign_id"::text,
    (v_rec."tenant_id"::text)::text,
    'campaign_recipient.skipped:' || v_rec."id"::text,
    'better-supabase/campaigns'
  );
          continue;
        end if;
        update "better_supabase"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."tenant_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "better_supabase"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "better_supabase"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "better_supabase"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "better_supabase"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "better_supabase"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "better_supabase"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_camp "better_supabase"."campaigns";
  v_supp "better_supabase"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "better_supabase"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "better_supabase"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "better_supabase"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "better_supabase"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."tenant_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("tenant_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      perform "better_supabase".emit_event(
    'campaign_suppression.created',
    jsonb_build_object('organizationId', v_supp."tenant_id", 'id', v_supp."id", 'channel', v_supp."channel", 'reason', v_supp."reason", 'source', v_supp."source"),
    'campaign-suppressions/' || v_supp."id"::text,
    (v_supp."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
    end if;
  end if;
  if v_status = 'bounced' then
    perform "better_supabase".emit_event(
    'campaign_recipient.bounced',
    jsonb_build_object('organizationId', v_rec."tenant_id", 'id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'channel', v_camp."channel", 'reason', v_rec."reason"),
    'campaigns/' || v_rec."campaign_id"::text,
    (v_rec."tenant_id"::text)::text,
    'campaign_recipient.bounced:' || v_rec."id"::text,
    'better-supabase/campaigns'
  );
  elsif v_status = 'complained' then
    perform "better_supabase".emit_event(
    'campaign_recipient.complained',
    jsonb_build_object('organizationId', v_rec."tenant_id", 'id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'channel', v_camp."channel", 'reason', v_rec."reason"),
    'campaigns/' || v_rec."campaign_id"::text,
    (v_rec."tenant_id"::text)::text,
    'campaign_recipient.complained:' || v_rec."id"::text,
    'better-supabase/campaigns'
  );
  else
    perform "better_supabase".emit_event(
    'campaign_recipient.unsubscribed',
    jsonb_build_object('organizationId', v_rec."tenant_id", 'id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'channel', v_camp."channel", 'reason', v_rec."reason"),
    'campaigns/' || v_rec."campaign_id"::text,
    (v_rec."tenant_id"::text)::text,
    'campaign_recipient.unsubscribed:' || v_rec."id"::text,
    'better-supabase/campaigns'
  );
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "better_supabase"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    perform "better_supabase".emit_event(
    'campaign_suppression.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'channel', v_row."channel", 'reason', v_row."reason", 'source', v_row."source"),
    'campaign-suppressions/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/campaigns'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "better_supabase"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_row "better_supabase"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "better_supabase"."campaign_recipients" y
  join "better_supabase"."campaigns" x on x."id" = y."campaign_id"
  where y."tenant_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "better_supabase"."campaign_conversions" ("campaign_id", "recipient_id", "tenant_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    perform "better_supabase".emit_event(
    'campaign_conversion.recorded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'value', v_row."value", 'currency', v_row."currency"),
    'campaigns/' || v_row."campaign_id"::text,
    (v_row."tenant_id"::text)::text,
    'campaign_conversion.recorded:' || v_row."id"::text,
    'better-supabase/campaigns'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."campaigns" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaigns" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaigns" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaigns" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_recipients" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_recipients" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_recipients" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_recipients" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_suppressions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_suppressions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_suppressions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_suppressions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_conversions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_conversions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_conversions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_conversions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_test_sends" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_test_sends" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_test_sends" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_test_sends" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "campaign_conversions_tenant_idx" on "better_supabase"."campaign_conversions" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.campaigns deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"campaign","event_prefix":"campaign"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.campaign_recipients deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"campaign_recipient","event_prefix":"campaign_recipient"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.campaign_suppressions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"campaign_suppression","event_prefix":"campaign_suppression"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.campaign_conversions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"campaign_conversion","event_prefix":"campaign_conversion"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:37b659a893c1876bdb911a68eac7496ea28c0ca49cd2ada0fc655306286caff1
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
create table "app_private"."campaigns" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200),
  "channel" text not null constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp')),
  "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null,
  "subject_type" text,
  "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998),
  "body_text" text not null constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000),
  "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000),
  "template_id" uuid,
  "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000),
  "scheduled_at" timestamptz,
  "launched_at" timestamptz,
  "completed_at" timestamptz,
  "recipient_count" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);
create index campaigns_status_idx on "app_private"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index campaigns_segment_idx on "app_private"."campaigns" ("segment_id") where "segment_id" is not null;
create index campaigns_created_by_idx on "app_private"."campaigns" ("created_by") where "created_by" is not null;
alter table "app_private"."campaigns" enable row level security;
revoke all on "app_private"."campaigns" from public, anon, authenticated;
grant select on "app_private"."campaigns" to authenticated;
grant all on "app_private"."campaigns" to service_role;
create table "app_private"."campaign_recipients" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "app_private"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "address" text,
  "variables" jsonb not null default '{}'::jsonb,
  "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200),
  "provider" text,
  "provider_message_id" text,
  "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000),
  "claimed_at" timestamptz,
  "sent_at" timestamptz,
  "opened_at" timestamptz,
  "clicked_at" timestamptz,
  "replied_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("campaign_id", "subject_type", "subject_id")
);
create index campaign_recipients_queue_idx on "app_private"."campaign_recipients" ("campaign_id", "status", "id");
create index campaign_recipients_message_idx on "app_private"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index campaign_recipients_subject_idx on "app_private"."campaign_recipients" ("tenant_id", "subject_type", "subject_id", "sent_at" desc);
create index campaign_recipients_address_idx on "app_private"."campaign_recipients" ("tenant_id", "address");
create index campaign_recipients_sending_idx on "app_private"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "app_private"."campaign_recipients" enable row level security;
revoke all on "app_private"."campaign_recipients" from public, anon, authenticated;
grant select on "app_private"."campaign_recipients" to authenticated;
grant all on "app_private"."campaign_recipients" to service_role;
create table "app_private"."campaign_suppressions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp')),
  "address" text not null constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320),
  "reason" text not null constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100),
  "campaign_id" uuid references "app_private"."campaigns" ("id") on delete set null,
  "detail" jsonb not null default '{}'::jsonb,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "channel", "address")
);
create index campaign_suppressions_campaign_idx on "app_private"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index campaign_suppressions_created_by_idx on "app_private"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "app_private"."campaign_suppressions" enable row level security;
revoke all on "app_private"."campaign_suppressions" from public, anon, authenticated;
grant select on "app_private"."campaign_suppressions" to authenticated;
grant all on "app_private"."campaign_suppressions" to service_role;
create table "app_private"."campaign_conversions" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "app_private"."campaigns" ("id") on delete cascade,
  "recipient_id" uuid not null references "app_private"."campaign_recipients" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200),
  "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0),
  "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_at" timestamptz not null default now(),
  "detail" jsonb not null default '{}'::jsonb,
  constraint bsb_campaign_conversions_check check (("value" is null) = ("currency" is null))
);
create unique index "bsb_campaign_conversions_reference_key" on "app_private"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index campaign_conversions_recipient_idx on "app_private"."campaign_conversions" ("recipient_id");
alter table "app_private"."campaign_conversions" enable row level security;
revoke all on "app_private"."campaign_conversions" from public, anon, authenticated;
grant select on "app_private"."campaign_conversions" to authenticated;
grant all on "app_private"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table "app_private"."campaign_test_sends" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "app_private"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "address" text not null constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320),
  "sent_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index campaign_test_sends_campaign_idx on "app_private"."campaign_test_sends" ("campaign_id", "created_at");
create index campaign_test_sends_tenant_idx on "app_private"."campaign_test_sends" ("tenant_id", "created_at");
create index campaign_test_sends_sent_by_idx on "app_private"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "app_private"."campaign_test_sends" enable row level security;
revoke all on "app_private"."campaign_test_sends" from public, anon, authenticated;
grant select on "app_private"."campaign_test_sends" to authenticated;
grant all on "app_private"."campaign_test_sends" to service_role;
create policy bsb_campaigns_read on "app_private"."campaigns"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_recipients_read on "app_private"."campaign_recipients"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_read on "app_private"."campaign_suppressions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_conversions_read on "app_private"."campaign_conversions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_read on "app_private"."campaign_test_sends"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "app_private"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "app_private"."campaigns";
  v_row "app_private"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "app_private"."campaigns" x
    where x."id" = v_id and x."tenant_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."tenant_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "app_private"."campaigns" ("tenant_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "app_private"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "app_private"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."tenant_id", 'campaigns.read'), false)
$$;
revoke execute on function "app_private"."get_campaign"(uuid) from public, anon;
grant execute on function "app_private"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "app_private"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "app_private"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
begin
  update "app_private"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "app_private"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    null;
  end if;
end;
$$;
revoke execute on function "app_private"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "app_private"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."campaigns";
  v_type text;
begin
  select * into v_row from "app_private"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "app_private"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "app_private"."campaign_audience"(v_row."id")
  ), added as (
    insert into "app_private"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "app_private"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "app_private"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  perform "app_private"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "app_private"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "app_private"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
  v_type text;
begin
  select * into v_row from "app_private"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "app_private"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "app_private"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "app_private"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "app_private"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "app_private"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "app_private"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "app_private"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "app_private"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  null;
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "app_private"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "app_private"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "app_private"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
begin
  select * into v_row from "app_private"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "app_private"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "app_private"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "app_private"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "app_private"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "app_private"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."cancel_campaign"(uuid) from public, anon;
grant execute on function "app_private"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "app_private"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
begin
  select * into v_row from "app_private"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "app_private"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "app_private"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "app_private"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "app_private"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "app_private"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "app_private"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "app_private"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "app_private"."campaign_stats"(uuid) from public, anon;
grant execute on function "app_private"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "app_private"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaigns";
begin
  select * into v_row from "app_private"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "app_private"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "app_private"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "app_private"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "app_private"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "app_private"."campaign_suppressions" x
    where x."tenant_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "app_private"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "app_private"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "app_private"."campaign_suppressions" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "app_private"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "app_private"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "app_private"."campaign_suppressions" z
      where z."tenant_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "app_private"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "app_private"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "app_private"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "app_private"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "app_private"."campaigns";
  v_rec "app_private"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "app_private"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "app_private"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "app_private"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "app_private"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "app_private"."campaign_suppressions" z
          where z."tenant_id" = v_rec."tenant_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "app_private"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          null;
          continue;
        end if;
        update "app_private"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."tenant_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "app_private"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "app_private"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "app_private"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "app_private"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "app_private"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "app_private"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "app_private"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "app_private"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "app_private"."campaign_recipients";
  v_camp "app_private"."campaigns";
  v_supp "app_private"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "app_private"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "app_private"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "app_private"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "app_private"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "app_private"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."tenant_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("tenant_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      null;
    end if;
  end if;
  if v_status = 'bounced' then
    null;
  elsif v_status = 'complained' then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "app_private"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "app_private"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "app_private"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "app_private"."campaign_suppressions" x
    where x."tenant_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "app_private"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "app_private"."campaign_recipients";
  v_row "app_private"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "app_private"."campaign_recipients" y
  join "app_private"."campaigns" x on x."id" = y."campaign_id"
  where y."tenant_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "app_private"."campaign_conversions" ("campaign_id", "recipient_id", "tenant_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "app_private"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "app_private"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "app_private"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."campaigns" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."campaigns" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."campaigns" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."campaigns" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."campaign_recipients" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."campaign_recipients" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."campaign_recipients" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."campaign_recipients" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."campaign_suppressions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."campaign_suppressions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."campaign_suppressions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."campaign_suppressions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."campaign_conversions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."campaign_conversions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."campaign_conversions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."campaign_conversions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."campaign_test_sends" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."campaign_test_sends" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."campaign_test_sends" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."campaign_test_sends" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "campaign_conversions_tenant_idx" on "app_private"."campaign_conversions" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:baf34ba2e67bd8c78f67cf8feb7ca443936d894fbf6b4d8d50832f50dc9ed97c
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
create table "better_supabase"."campaigns" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200),
  "channel" text not null constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp')),
  "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null,
  "subject_type" text,
  "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998),
  "body_text" text not null constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000),
  "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000),
  "template_id" uuid,
  "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000),
  "scheduled_at" timestamptz,
  "launched_at" timestamptz,
  "completed_at" timestamptz,
  "recipient_count" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);
create index campaigns_status_idx on "better_supabase"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index campaigns_segment_idx on "better_supabase"."campaigns" ("segment_id") where "segment_id" is not null;
create index campaigns_created_by_idx on "better_supabase"."campaigns" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaigns" enable row level security;
revoke all on "better_supabase"."campaigns" from public, anon, authenticated;
grant select on "better_supabase"."campaigns" to authenticated;
grant all on "better_supabase"."campaigns" to service_role;
create table "better_supabase"."campaign_recipients" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "address" text,
  "variables" jsonb not null default '{}'::jsonb,
  "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200),
  "provider" text,
  "provider_message_id" text,
  "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000),
  "claimed_at" timestamptz,
  "sent_at" timestamptz,
  "opened_at" timestamptz,
  "clicked_at" timestamptz,
  "replied_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("campaign_id", "subject_type", "subject_id")
);
create index campaign_recipients_queue_idx on "better_supabase"."campaign_recipients" ("campaign_id", "status", "id");
create index campaign_recipients_message_idx on "better_supabase"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index campaign_recipients_subject_idx on "better_supabase"."campaign_recipients" ("tenant_id", "subject_type", "subject_id", "sent_at" desc);
create index campaign_recipients_address_idx on "better_supabase"."campaign_recipients" ("tenant_id", "address");
create index campaign_recipients_sending_idx on "better_supabase"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "better_supabase"."campaign_recipients" enable row level security;
revoke all on "better_supabase"."campaign_recipients" from public, anon, authenticated;
grant select on "better_supabase"."campaign_recipients" to authenticated;
grant all on "better_supabase"."campaign_recipients" to service_role;
create table "better_supabase"."campaign_suppressions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp')),
  "address" text not null constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320),
  "reason" text not null constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100),
  "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete set null,
  "detail" jsonb not null default '{}'::jsonb,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "channel", "address")
);
create index campaign_suppressions_campaign_idx on "better_supabase"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index campaign_suppressions_created_by_idx on "better_supabase"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaign_suppressions" enable row level security;
revoke all on "better_supabase"."campaign_suppressions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_suppressions" to authenticated;
grant all on "better_supabase"."campaign_suppressions" to service_role;
create table "better_supabase"."campaign_conversions" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "recipient_id" uuid not null references "better_supabase"."campaign_recipients" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200),
  "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0),
  "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_at" timestamptz not null default now(),
  "detail" jsonb not null default '{}'::jsonb,
  constraint bsb_campaign_conversions_check check (("value" is null) = ("currency" is null))
);
create unique index "bsb_campaign_conversions_reference_key" on "better_supabase"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index campaign_conversions_recipient_idx on "better_supabase"."campaign_conversions" ("recipient_id");
alter table "better_supabase"."campaign_conversions" enable row level security;
revoke all on "better_supabase"."campaign_conversions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_conversions" to authenticated;
grant all on "better_supabase"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table "better_supabase"."campaign_test_sends" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "address" text not null constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320),
  "sent_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index campaign_test_sends_campaign_idx on "better_supabase"."campaign_test_sends" ("campaign_id", "created_at");
create index campaign_test_sends_tenant_idx on "better_supabase"."campaign_test_sends" ("tenant_id", "created_at");
create index campaign_test_sends_sent_by_idx on "better_supabase"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "better_supabase"."campaign_test_sends" enable row level security;
revoke all on "better_supabase"."campaign_test_sends" from public, anon, authenticated;
grant select on "better_supabase"."campaign_test_sends" to authenticated;
grant all on "better_supabase"."campaign_test_sends" to service_role;
create policy bsb_campaigns_read on "better_supabase"."campaigns"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_recipients_read on "better_supabase"."campaign_recipients"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_read on "better_supabase"."campaign_suppressions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_conversions_read on "better_supabase"."campaign_conversions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_read on "better_supabase"."campaign_test_sends"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "better_supabase"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."campaigns";
  v_row "better_supabase"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."campaigns" x
    where x."id" = v_id and x."tenant_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."tenant_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."campaigns" ("tenant_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."tenant_id", 'campaigns.read'), false)
$$;
revoke execute on function "better_supabase"."get_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "better_supabase"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "better_supabase"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  update "better_supabase"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "better_supabase"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "better_supabase"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "better_supabase"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "better_supabase"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  null;
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "better_supabase"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "better_supabase"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "better_supabase"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "better_supabase"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "better_supabase"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "better_supabase"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."campaign_stats"(uuid) from public, anon;
grant execute on function "better_supabase"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "better_supabase"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "better_supabase"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "better_supabase"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "better_supabase"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "better_supabase"."campaign_suppressions" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "better_supabase"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "better_supabase"."campaign_suppressions" z
      where z."tenant_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "better_supabase"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "better_supabase"."campaigns";
  v_rec "better_supabase"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "better_supabase"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "better_supabase"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "better_supabase"."campaign_suppressions" z
          where z."tenant_id" = v_rec."tenant_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          null;
          continue;
        end if;
        update "better_supabase"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."tenant_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "better_supabase"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "better_supabase"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "better_supabase"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "better_supabase"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "better_supabase"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "better_supabase"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_camp "better_supabase"."campaigns";
  v_supp "better_supabase"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "better_supabase"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "better_supabase"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "better_supabase"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "better_supabase"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."tenant_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("tenant_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      null;
    end if;
  end if;
  if v_status = 'bounced' then
    null;
  elsif v_status = 'complained' then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "better_supabase"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "better_supabase"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_row "better_supabase"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "better_supabase"."campaign_recipients" y
  join "better_supabase"."campaigns" x on x."id" = y."campaign_id"
  where y."tenant_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "better_supabase"."campaign_conversions" ("campaign_id", "recipient_id", "tenant_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."campaigns" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaigns" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaigns" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaigns" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_recipients" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_recipients" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_recipients" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_recipients" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_suppressions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_suppressions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_suppressions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_suppressions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_conversions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_conversions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_conversions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_conversions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_test_sends" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_test_sends" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_test_sends" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_test_sends" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "campaign_conversions_tenant_idx" on "better_supabase"."campaign_conversions" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.campaigns.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_campaign"($1, $2) $$;
revoke execute on function "api"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_campaign"($1) $$;
revoke execute on function "api"."get_campaign"(uuid) from public, anon;
grant execute on function "api"."get_campaign"(uuid) to authenticated, service_role;

create or replace function "api"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_campaigns"($1, $2) $$;
revoke execute on function "api"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."launch_campaign"($1, $2, $3) $$;
revoke execute on function "api"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "api"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

create or replace function "api"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."preview_campaign_audience"($1, $2, $3) $$;
revoke execute on function "api"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "api"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

create or replace function "api"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_campaign_test_send"($1, $2) $$;
revoke execute on function "api"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "api"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

create or replace function "api"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_campaign_launch_approval"($1, $2, $3) $$;
revoke execute on function "api"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "api"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;

create or replace function "api"."cancel_campaign"(campaign uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_campaign"($1) $$;
revoke execute on function "api"."cancel_campaign"(uuid) from public, anon;
grant execute on function "api"."cancel_campaign"(uuid) to authenticated, service_role;

create or replace function "api"."campaign_stats"(campaign uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."campaign_stats"($1) $$;
revoke execute on function "api"."campaign_stats"(uuid) from public, anon;
grant execute on function "api"."campaign_stats"(uuid) to authenticated, service_role;

create or replace function "api"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_campaign_recipients"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "api"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

create or replace function "api"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."add_campaign_suppression"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "api"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "api"."remove_campaign_suppression"(suppression uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."remove_campaign_suppression"($1) $$;
revoke execute on function "api"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "api"."remove_campaign_suppression"(uuid) to authenticated, service_role;

create or replace function "api"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_campaign_suppressions"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "api"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

create or replace function "api"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_campaign_batch"($1, $2) $$;
revoke execute on function "api"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."claim_campaign_batch"(uuid, integer) to service_role;

create or replace function "api"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_campaign_delivery"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "api"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

create or replace function "api"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_campaign_feedback"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

create or replace function "api"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unsubscribe_campaign_address"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "api"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

create or replace function "api"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_campaign_conversion"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "api"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:286e9c0c3fb3edc584e5f56450d5cd339bd4c5703e97b00ea8b28a26a991001a
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
-- better_supabase.campaigns is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."campaigns" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."campaigns" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."campaigns" add column if not exists "key" text constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."campaigns" add column if not exists "name" text constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."campaigns" add column if not exists "channel" text constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp'));
alter table "better_supabase"."campaigns" add column if not exists "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled'));
alter table "better_supabase"."campaigns" add column if not exists "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null;
alter table "better_supabase"."campaigns" add column if not exists "subject_type" text;
alter table "better_supabase"."campaigns" add column if not exists "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998);
alter table "better_supabase"."campaigns" add column if not exists "body_text" text constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000);
alter table "better_supabase"."campaigns" add column if not exists "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000);
alter table "better_supabase"."campaigns" add column if not exists "template_id" uuid;
alter table "better_supabase"."campaigns" add column if not exists "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$');
alter table "better_supabase"."campaigns" add column if not exists "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000);
alter table "better_supabase"."campaigns" add column if not exists "scheduled_at" timestamptz;
alter table "better_supabase"."campaigns" add column if not exists "launched_at" timestamptz;
alter table "better_supabase"."campaigns" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."campaigns" add column if not exists "recipient_count" integer not null default 0;
alter table "better_supabase"."campaigns" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."campaigns" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."campaigns" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "campaigns_id_idx" on "better_supabase"."campaigns" ("id");
create index if not exists campaigns_status_idx on "better_supabase"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index if not exists campaigns_segment_idx on "better_supabase"."campaigns" ("segment_id") where "segment_id" is not null;
create index if not exists campaigns_created_by_idx on "better_supabase"."campaigns" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaigns" enable row level security;
grant select on "better_supabase"."campaigns" to authenticated;
grant all on "better_supabase"."campaigns" to service_role;
-- better_supabase.campaign_recipients is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."campaign_recipients" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."campaign_recipients" add column if not exists "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete cascade;
alter table "better_supabase"."campaign_recipients" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."campaign_recipients" add column if not exists "subject_type" text;
alter table "better_supabase"."campaign_recipients" add column if not exists "subject_id" text;
alter table "better_supabase"."campaign_recipients" add column if not exists "address" text;
alter table "better_supabase"."campaign_recipients" add column if not exists "variables" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."campaign_recipients" add column if not exists "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed'));
alter table "better_supabase"."campaign_recipients" add column if not exists "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200);
alter table "better_supabase"."campaign_recipients" add column if not exists "provider" text;
alter table "better_supabase"."campaign_recipients" add column if not exists "provider_message_id" text;
alter table "better_supabase"."campaign_recipients" add column if not exists "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000);
alter table "better_supabase"."campaign_recipients" add column if not exists "claimed_at" timestamptz;
alter table "better_supabase"."campaign_recipients" add column if not exists "sent_at" timestamptz;
alter table "better_supabase"."campaign_recipients" add column if not exists "opened_at" timestamptz;
alter table "better_supabase"."campaign_recipients" add column if not exists "clicked_at" timestamptz;
alter table "better_supabase"."campaign_recipients" add column if not exists "replied_at" timestamptz;
alter table "better_supabase"."campaign_recipients" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."campaign_recipients" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "campaign_recipients_id_idx" on "better_supabase"."campaign_recipients" ("id");
create index if not exists campaign_recipients_queue_idx on "better_supabase"."campaign_recipients" ("campaign_id", "status", "id");
create index if not exists campaign_recipients_message_idx on "better_supabase"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index if not exists campaign_recipients_subject_idx on "better_supabase"."campaign_recipients" ("tenant_id", "subject_type", "subject_id", "sent_at" desc);
create index if not exists campaign_recipients_address_idx on "better_supabase"."campaign_recipients" ("tenant_id", "address");
create index if not exists campaign_recipients_sending_idx on "better_supabase"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "better_supabase"."campaign_recipients" enable row level security;
grant select on "better_supabase"."campaign_recipients" to authenticated;
grant all on "better_supabase"."campaign_recipients" to service_role;
-- better_supabase.campaign_suppressions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."campaign_suppressions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."campaign_suppressions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."campaign_suppressions" add column if not exists "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp'));
alter table "better_supabase"."campaign_suppressions" add column if not exists "address" text constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320);
alter table "better_supabase"."campaign_suppressions" add column if not exists "reason" text constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual'));
alter table "better_supabase"."campaign_suppressions" add column if not exists "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100);
alter table "better_supabase"."campaign_suppressions" add column if not exists "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete set null;
alter table "better_supabase"."campaign_suppressions" add column if not exists "detail" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."campaign_suppressions" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."campaign_suppressions" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "campaign_suppressions_id_idx" on "better_supabase"."campaign_suppressions" ("id");
create index if not exists campaign_suppressions_campaign_idx on "better_supabase"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index if not exists campaign_suppressions_created_by_idx on "better_supabase"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaign_suppressions" enable row level security;
grant select on "better_supabase"."campaign_suppressions" to authenticated;
grant all on "better_supabase"."campaign_suppressions" to service_role;
-- better_supabase.campaign_conversions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."campaign_conversions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."campaign_conversions" add column if not exists "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete cascade;
alter table "better_supabase"."campaign_conversions" add column if not exists "recipient_id" uuid references "better_supabase"."campaign_recipients" ("id") on delete cascade;
alter table "better_supabase"."campaign_conversions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."campaign_conversions" add column if not exists "subject_type" text;
alter table "better_supabase"."campaign_conversions" add column if not exists "subject_id" text;
alter table "better_supabase"."campaign_conversions" add column if not exists "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200);
alter table "better_supabase"."campaign_conversions" add column if not exists "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0);
alter table "better_supabase"."campaign_conversions" add column if not exists "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."campaign_conversions" add column if not exists "occurred_at" timestamptz not null default now();
alter table "better_supabase"."campaign_conversions" add column if not exists "detail" jsonb not null default '{}'::jsonb;
create index if not exists "campaign_conversions_id_idx" on "better_supabase"."campaign_conversions" ("id");
create unique index if not exists "bsb_campaign_conversions_reference_key" on "better_supabase"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index if not exists campaign_conversions_recipient_idx on "better_supabase"."campaign_conversions" ("recipient_id");
alter table "better_supabase"."campaign_conversions" enable row level security;
grant select on "better_supabase"."campaign_conversions" to authenticated;
grant all on "better_supabase"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
-- better_supabase.campaign_test_sends is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."campaign_test_sends" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."campaign_test_sends" add column if not exists "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete cascade;
alter table "better_supabase"."campaign_test_sends" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."campaign_test_sends" add column if not exists "address" text constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320);
alter table "better_supabase"."campaign_test_sends" add column if not exists "sent_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."campaign_test_sends" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "campaign_test_sends_id_idx" on "better_supabase"."campaign_test_sends" ("id");
create index if not exists campaign_test_sends_campaign_idx on "better_supabase"."campaign_test_sends" ("campaign_id", "created_at");
create index if not exists campaign_test_sends_tenant_idx on "better_supabase"."campaign_test_sends" ("tenant_id", "created_at");
create index if not exists campaign_test_sends_sent_by_idx on "better_supabase"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "better_supabase"."campaign_test_sends" enable row level security;
grant select on "better_supabase"."campaign_test_sends" to authenticated;
grant all on "better_supabase"."campaign_test_sends" to service_role;
create policy bsb_campaigns_select on "better_supabase"."campaigns"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('campaigns.read')));
create policy bsb_campaign_recipients_select on "better_supabase"."campaign_recipients"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_select on "better_supabase"."campaign_suppressions"
  for select to authenticated
  using ("tenant_id" in (select better_supabase.tenant_ids_with('campaigns.read')));
create policy bsb_campaign_conversions_select on "better_supabase"."campaign_conversions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_select on "better_supabase"."campaign_test_sends"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "better_supabase"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."campaigns";
  v_row "better_supabase"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."campaigns" x
    where x."id" = v_id and x."tenant_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."tenant_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."campaigns" ("tenant_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."tenant_id", 'campaigns.read'), false)
$$;
revoke execute on function "better_supabase"."get_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "better_supabase"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."tenant_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "better_supabase"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  update "better_supabase"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "better_supabase"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "better_supabase"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "better_supabase"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "better_supabase"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  null;
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "better_supabase"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "better_supabase"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "better_supabase"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "better_supabase"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "better_supabase"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "better_supabase"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."campaign_stats"(uuid) from public, anon;
grant execute on function "better_supabase"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "better_supabase"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "better_supabase"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "better_supabase"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "better_supabase"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "better_supabase"."campaign_suppressions" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "better_supabase"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "better_supabase"."campaign_suppressions" z
      where z."tenant_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "better_supabase"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "better_supabase"."campaigns";
  v_rec "better_supabase"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "better_supabase"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "better_supabase"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "better_supabase"."campaign_suppressions" z
          where z."tenant_id" = v_rec."tenant_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          null;
          continue;
        end if;
        update "better_supabase"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."tenant_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "better_supabase"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "better_supabase"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "better_supabase"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "better_supabase"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "better_supabase"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "better_supabase"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_camp "better_supabase"."campaigns";
  v_supp "better_supabase"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "better_supabase"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "better_supabase"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "better_supabase"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "better_supabase"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."tenant_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("tenant_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      null;
    end if;
  end if;
  if v_status = 'bounced' then
    null;
  elsif v_status = 'complained' then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "better_supabase"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("tenant_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("tenant_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."tenant_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "better_supabase"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_row "better_supabase"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "better_supabase"."campaign_recipients" y
  join "better_supabase"."campaigns" x on x."id" = y."campaign_id"
  where y."tenant_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "better_supabase"."campaign_conversions" ("campaign_id", "recipient_id", "tenant_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."tenant_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."campaigns" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('campaigns.read')))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaigns" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."campaigns" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."campaigns" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_recipients" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_recipients" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_recipients" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_recipients" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_suppressions" as restrictive
  for select to public
  using (
    "tenant_id" in (select better_supabase.member_organization_ids())
    or ("tenant_id" in (select better_supabase.tenant_ids_with('campaigns.read')))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_suppressions" as restrictive
  for insert to public
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_suppressions" as restrictive
  for update to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()))
  with check ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_suppressions" as restrictive
  for delete to public
  using ("tenant_id" in (select better_supabase.member_organization_ids()));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_conversions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_conversions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_conversions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_conversions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_test_sends" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_test_sends" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_test_sends" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_test_sends" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "campaign_conversions_tenant_idx" on "better_supabase"."campaign_conversions" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block campaigns@1 managed
-- @bsb-hash sha256:2d14061b03192c307b1fd92e6b98ba2abf1ba1ae960233dd7a9ed11aee301e15
-- Marketing campaigns to a segment: per-channel consent checked at send time, a suppression list that holds back an address on every channel, throttled batches for your sender, bounce, complaint and one-click unsubscribe feedback, and conversions attributed to the campaign that reached the record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Campaigns: a segment as the audience, a message with merge fields, optional
-- per-channel consent, a suppression list checked at send time, throttled
-- batches for a sender to deliver, bounce, complaint and unsubscribe feedback,
-- and conversions attributed to the last campaign that reached the record.
create table "better_supabase"."campaigns" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "key" text not null constraint bsb_campaigns_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_campaigns_name_check check (length("name") >= 1 and length("name") <= 200),
  "channel" text not null constraint bsb_campaigns_channel_check check ("channel" in ('email', 'sms', 'whatsapp')),
  "status" text not null default 'draft' constraint bsb_campaigns_status_check check ("status" in ('draft', 'scheduled', 'sending', 'sent', 'cancelled')),
  "segment_id" uuid references "better_supabase"."segments" ("id") on delete set null,
  "subject_type" text,
  "subject_line" text constraint bsb_campaigns_subject_line_check check (length("subject_line") <= 998),
  "body_text" text not null constraint bsb_campaigns_body_text_check check (length("body_text") >= 1 and length("body_text") <= 100000),
  "body_html" text constraint bsb_campaigns_body_html_check check (length("body_html") <= 500000),
  "template_id" uuid,
  "consent_purpose" text constraint bsb_campaigns_consent_purpose_check check ("consent_purpose" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "throttle_per_minute" integer not null default 60 constraint bsb_campaigns_throttle_per_minute_check check ("throttle_per_minute" >= 1 and "throttle_per_minute" <= 10000),
  "scheduled_at" timestamptz,
  "launched_at" timestamptz,
  "completed_at" timestamptz,
  "recipient_count" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "key")
);
create index campaigns_status_idx on "better_supabase"."campaigns" ("status", "scheduled_at") where "status" in ('scheduled', 'sending');
create index campaigns_segment_idx on "better_supabase"."campaigns" ("segment_id") where "segment_id" is not null;
create index campaigns_created_by_idx on "better_supabase"."campaigns" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaigns" enable row level security;
revoke all on "better_supabase"."campaigns" from public, anon, authenticated;
grant select on "better_supabase"."campaigns" to authenticated;
grant all on "better_supabase"."campaigns" to service_role;
create table "better_supabase"."campaign_recipients" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "address" text,
  "variables" jsonb not null default '{}'::jsonb,
  "status" text not null default 'queued' constraint bsb_campaign_recipients_status_check check ("status" in ('queued', 'sending', 'sent', 'failed', 'skipped', 'bounced', 'complained', 'unsubscribed')),
  "reason" text constraint bsb_campaign_recipients_reason_check check (length("reason") <= 200),
  "provider" text,
  "provider_message_id" text,
  "error" text constraint bsb_campaign_recipients_error_check check (length("error") <= 2000),
  "claimed_at" timestamptz,
  "sent_at" timestamptz,
  "opened_at" timestamptz,
  "clicked_at" timestamptz,
  "replied_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("campaign_id", "subject_type", "subject_id")
);
create index campaign_recipients_queue_idx on "better_supabase"."campaign_recipients" ("campaign_id", "status", "id");
create index campaign_recipients_message_idx on "better_supabase"."campaign_recipients" ("provider", "provider_message_id") where "provider_message_id" is not null;
create index campaign_recipients_subject_idx on "better_supabase"."campaign_recipients" ("org_id", "subject_type", "subject_id", "sent_at" desc);
create index campaign_recipients_address_idx on "better_supabase"."campaign_recipients" ("org_id", "address");
create index campaign_recipients_sending_idx on "better_supabase"."campaign_recipients" ("campaign_id", "claimed_at") where "claimed_at" is not null;
alter table "better_supabase"."campaign_recipients" enable row level security;
revoke all on "better_supabase"."campaign_recipients" from public, anon, authenticated;
grant select on "better_supabase"."campaign_recipients" to authenticated;
grant all on "better_supabase"."campaign_recipients" to service_role;
create table "better_supabase"."campaign_suppressions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "channel" text not null default '*' constraint bsb_campaign_suppressions_channel_check check ("channel" in ('*', 'email', 'sms', 'whatsapp')),
  "address" text not null constraint bsb_campaign_suppressions_address_check check ("address" = lower(btrim("address")) and length("address") >= 1 and length("address") <= 320),
  "reason" text not null constraint bsb_campaign_suppressions_reason_check check ("reason" in ('unsubscribed', 'bounce', 'complaint', 'manual')),
  "source" text constraint bsb_campaign_suppressions_source_check check (length("source") <= 100),
  "campaign_id" uuid references "better_supabase"."campaigns" ("id") on delete set null,
  "detail" jsonb not null default '{}'::jsonb,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  unique ("org_id", "channel", "address")
);
create index campaign_suppressions_campaign_idx on "better_supabase"."campaign_suppressions" ("campaign_id") where "campaign_id" is not null;
create index campaign_suppressions_created_by_idx on "better_supabase"."campaign_suppressions" ("created_by") where "created_by" is not null;
alter table "better_supabase"."campaign_suppressions" enable row level security;
revoke all on "better_supabase"."campaign_suppressions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_suppressions" to authenticated;
grant all on "better_supabase"."campaign_suppressions" to service_role;
create table "better_supabase"."campaign_conversions" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "recipient_id" uuid not null references "better_supabase"."campaign_recipients" ("id") on delete cascade,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "reference" text constraint bsb_campaign_conversions_reference_check check (length("reference") <= 200),
  "value" bigint constraint bsb_campaign_conversions_value_check check ("value" >= 0),
  "currency" text constraint bsb_campaign_conversions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_at" timestamptz not null default now(),
  "detail" jsonb not null default '{}'::jsonb,
  constraint bsb_campaign_conversions_check check (("value" is null) = ("currency" is null))
);
create unique index "bsb_campaign_conversions_reference_key" on "better_supabase"."campaign_conversions" ("campaign_id", "reference") where "reference" is not null;
create index campaign_conversions_recipient_idx on "better_supabase"."campaign_conversions" ("recipient_id");
alter table "better_supabase"."campaign_conversions" enable row level security;
revoke all on "better_supabase"."campaign_conversions" from public, anon, authenticated;
grant select on "better_supabase"."campaign_conversions" to authenticated;
grant all on "better_supabase"."campaign_conversions" to service_role;
-- One row per address a test send went to. They count against the hourly
-- test limit of the campaign and never become recipients, so stats and
-- suppressions ignore them.
create table "better_supabase"."campaign_test_sends" (
  "id" uuid primary key default gen_random_uuid(),
  "campaign_id" uuid not null references "better_supabase"."campaigns" ("id") on delete cascade,
  "org_id" uuid not null,
  "address" text not null constraint bsb_campaign_test_sends_address_check check (length("address") >= 1 and length("address") <= 320),
  "sent_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index campaign_test_sends_campaign_idx on "better_supabase"."campaign_test_sends" ("campaign_id", "created_at");
create index campaign_test_sends_tenant_idx on "better_supabase"."campaign_test_sends" ("org_id", "created_at");
create index campaign_test_sends_sent_by_idx on "better_supabase"."campaign_test_sends" ("sent_by") where "sent_by" is not null;
alter table "better_supabase"."campaign_test_sends" enable row level security;
revoke all on "better_supabase"."campaign_test_sends" from public, anon, authenticated;
grant select on "better_supabase"."campaign_test_sends" to authenticated;
grant all on "better_supabase"."campaign_test_sends" to service_role;
create policy bsb_campaigns_read on "better_supabase"."campaigns"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_recipients_read on "better_supabase"."campaign_recipients"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_suppressions_read on "better_supabase"."campaign_suppressions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_conversions_read on "better_supabase"."campaign_conversions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));
create policy bsb_campaign_test_sends_read on "better_supabase"."campaign_test_sends"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))));

-- Creates or changes a draft campaign: campaign is { id?, key, name, channel
-- (email, sms, whatsapp), segmentId?, subjectLine? (email needs one), bodyText,
-- bodyHtml?, templateId?, consentPurpose?, throttlePerMinute?, scheduledAt? }.
-- Needs campaigns.write. Only a draft changes.
create or replace function "better_supabase"."upsert_campaign"(tenant uuid, campaign jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."campaigns";
  v_row "better_supabase"."campaigns";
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
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_campaign.tenant, 'campaigns.write'), false) then
    raise exception 'You need campaigns.write to save a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if jsonb_typeof(campaign) is distinct from 'object' then
    raise exception 'campaign must be an object' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  v_id := nullif(campaign ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."campaigns" x
    where x."id" = v_id and x."org_id" = upsert_campaign.tenant for update;
    if v_old."id" is null then
      raise exception 'No campaign in this organization has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
    end if;
    if v_old."status" <> 'draft' then
      raise exception 'Only a draft campaign can change' using errcode = '55000', hint = 'CAMPAIGN_STATE';
    end if;
  end if;
  v_key := coalesce(nullif(trim(campaign ->> 'key'), ''), v_old."key");
  v_name := coalesce(nullif(trim(campaign ->> 'name'), ''), v_old."name");
  v_channel := coalesce(nullif(campaign ->> 'channel', ''), v_old."channel");
  v_subject := case when campaign ? 'subjectLine' then nullif(trim(campaign ->> 'subjectLine'), '') else v_old."subject_line" end;
  v_text := coalesce(nullif(campaign ->> 'bodyText', ''), v_old."body_text");
  v_html := case when campaign ? 'bodyHtml' then nullif(campaign ->> 'bodyHtml', '') else v_old."body_html" end;
  v_purpose := case when campaign ? 'consentPurpose' then nullif(trim(campaign ->> 'consentPurpose'), '') else v_old."consent_purpose" end;
  v_throttle := coalesce((campaign ->> 'throttlePerMinute')::integer, v_old."throttle_per_minute", 60);
  v_segment := case when campaign ? 'segmentId' then nullif(campaign ->> 'segmentId', '')::uuid else v_old."segment_id" end;
  v_at := case when campaign ? 'scheduledAt' then nullif(campaign ->> 'scheduledAt', '')::timestamptz else v_old."scheduled_at" end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'A campaign needs a key of lowercase letters, digits, hyphens and underscores' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_name is null or length(v_name) > 200 then
    raise exception 'A campaign needs a name of at most 200 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel is null or v_channel not in ('email', 'sms', 'whatsapp') then
    raise exception 'channel must be email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_channel = 'email' and v_subject is null then
    raise exception 'An email campaign needs a subject line' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_text is null then
    raise exception 'A campaign needs a text body' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_throttle is null or v_throttle < 1 or v_throttle > 10000 then
    raise exception 'throttlePerMinute must be between 1 and 10000' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_segment is not null then
    select x."subject_type" into v_type from "better_supabase"."segments" x
    where x."id" = v_segment and x."org_id" = upsert_campaign.tenant;
    if v_type is null then
      raise exception 'segmentId names no segment in this organization' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."campaigns" ("org_id", "key", "name", "channel", "segment_id", "subject_type", "subject_line", "body_text", "body_html", "template_id", "consent_purpose", "throttle_per_minute", "scheduled_at", "created_by")
    values (upsert_campaign.tenant, v_key, v_name, v_channel, v_segment, v_type, v_subject, v_text, v_html, nullif(campaign ->> 'templateId', '')::uuid, v_purpose, v_throttle, v_at, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."campaigns" x set
      "key" = v_key, "name" = v_name, "channel" = v_channel,
      "segment_id" = v_segment, "subject_type" = v_type, "subject_line" = v_subject,
      "body_text" = v_text, "body_html" = v_html,
      "template_id" = case when campaign ? 'templateId' then nullif(campaign ->> 'templateId', '')::uuid else x."template_id" end,
      "consent_purpose" = v_purpose, "throttle_per_minute" = v_throttle,
      "scheduled_at" = v_at, "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'Another campaign in this organization has this key' using errcode = '23505', hint = 'CAMPAIGN_KEY_TAKEN';
end;
$$;
revoke execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_campaign"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_campaign"(campaign uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."campaigns" x
  where x."id" = get_campaign.campaign and coalesce(better_supabase.can('tenant', x."org_id", 'campaigns.read'), false)
$$;
revoke execute on function "better_supabase"."get_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."get_campaign"(uuid) to authenticated, service_role;

-- The organization's campaigns as a keyset page, newest first. filters is {
-- status, channel (a value or a list), search (name, key), sort (createdAt,
-- name, launchedAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. Needs campaigns.read.
create or replace function "better_supabase"."page_campaigns"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_campaigns.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not coalesce(better_supabase.can('tenant', page_campaigns.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list campaigns' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'channel') then
      raise exception 'facet is one of status, channel' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'channel' then (x."channel")::text end) as v
      from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name', 'launchedAt') then
    raise exception 'sort is one of createdAt, name, launchedAt' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          lower(x."name") >= (v_after ->> 0)::text
          and (
            (lower(x."name") > (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          coalesce(x."launched_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."launched_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."launched_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'launchedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'channel', x."channel", 'status', x."status", 'segmentId', x."segment_id", 'subjectType', x."subject_type", 'subjectLine', x."subject_line", 'bodyText', x."body_text", 'bodyHtml', x."body_html", 'templateId', x."template_id", 'consentPurpose', x."consent_purpose", 'throttlePerMinute', x."throttle_per_minute", 'scheduledAt', x."scheduled_at", 'launchedAt', x."launched_at", 'completedAt', x."completed_at", 'recipientCount', x."recipient_count", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."launched_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (coalesce(x."launched_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."launched_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."campaigns" x
      where x."org_id" = page_campaigns.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'channel' is not null
        and jsonb_typeof(v_filters -> 'channel') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'channel') = 'array'
          and jsonb_array_length(v_filters -> 'channel') = 0
        )
      )
      or (x."channel")::text = any((case
        when jsonb_typeof(v_filters -> 'channel') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'channel'))
        else array[v_filters ->> 'channel']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_campaigns"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_campaigns"(uuid, jsonb) to authenticated, service_role;

-- Settles a campaign whose recipients are all done: sent, with campaign.sent.
create or replace function "better_supabase"."campaign_settle"(campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  update "better_supabase"."campaigns" x set "status" = 'sent', "completed_at" = now(), "updated_at" = now()
  where x."id" = campaign_settle.campaign and x."status" = 'sending'
    and not exists (
      select 1 from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = x."id" and y."status" in ('queued', 'sending')
    )
  returning * into v_row;
  if v_row."id" is not null then
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."campaign_settle"(uuid) from public, anon, authenticated;


-- Internal: the records the campaign's segment holds now, each with its address
-- on the campaign's channel, its merge values and why it would be held back:
-- no_address, suppressed or no_consent, null when it would be sent. Launches,
-- previews and launch approvals read it; it writes nothing.
create or replace function "better_supabase"."campaign_audience"(campaign uuid)
returns table (subject_id text, address text, variables jsonb, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."campaign_audience"(uuid) from public, anon, authenticated;

-- Refreshes the campaign's segment, turns its members into recipients (a record
-- without an address is skipped as no_address) and moves the campaign to
-- scheduled, or to sending when at is null or past. confirmed_count is the
-- audience the sender confirmed (preview_campaign_audience's reachable): the
-- launch fails with CAMPAIGN_AUDIENCE_CHANGED when more records would be sent.
-- With options.launchApproval and the approvals block, the latest launch
-- request must be approved for the campaign as it is now. Needs campaigns.send.

create or replace function "better_supabase"."launch_campaign"(campaign uuid, at timestamptz default null, confirmed_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "org_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."org_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."launch_campaign"(uuid, timestamptz, integer) to authenticated, service_role;

-- The audience a launch would build, without writing recipients: how many
-- records the segment holds, how many would be sent (reachable), how many
-- would be held back by reason, and up to sample_size of them (at most 20).
-- refresh re-evaluates the segment first, as a launch does, and needs
-- campaigns.send; without it the segment's current members are read. Needs
-- campaigns.read.
create or replace function "better_supabase"."preview_campaign_audience"(campaign uuid, sample_size integer default 5, refresh boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) from public, anon;
grant execute on function "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) to authenticated, service_role;

-- Claims a test send of the campaign's message: to addresses (at most 5), or to
-- the caller's own email address or phone number on the campaign's channel.
-- Each address counts against the campaign's 20 test messages an hour
-- and the organization's 100 (CAMPAIGN_TEST_RATE_LIMITED). Nothing becomes
-- a recipient, so stats, feedback and suppressions never see a test. Returns
-- the message to render and the addresses. Needs campaigns.write.
create or replace function "better_supabase"."claim_campaign_test_send"(campaign uuid, addresses text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."org_id" = v_row."org_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."org_id" = v_row."org_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "org_id", "address", "sent_by")
  select v_row."id", v_row."org_id", e, auth.uid() from unnest(v_to) e;
  null;
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."org_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."claim_campaign_test_send"(uuid, text[]) to authenticated, service_role;

-- Asks for approval to launch a draft campaign (options.launchApproval with the
-- approvals block), under the organization's policy for campaign launch or the
-- default one: a holder of campaigns.manage other than the requester. The
-- request carries the reachable audience, the confirmed count and a hash of
-- the message, so a campaign changed after approval needs a new one. Needs
-- campaigns.send.
create or replace function "better_supabase"."request_campaign_launch_approval"(campaign uuid, confirmed_count integer default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$$;
revoke execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) from public, anon;
grant execute on function "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) to authenticated, service_role;


-- Cancels a draft, scheduled or sending campaign: its queued recipients are
-- skipped as cancelled. Needs campaigns.send.
create or replace function "better_supabase"."cancel_campaign"(campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = cancel_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to cancel a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'scheduled', 'sending') then
    raise exception 'Only a draft, scheduled or sending campaign can be cancelled' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'cancelled', "updated_at" = now()
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  update "better_supabase"."campaigns" x set "status" = 'cancelled', "completed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_campaign"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_campaign"(uuid) to authenticated, service_role;

-- Counts of a campaign's recipients by status, opens, clicks, replies, and the
-- conversions attributed to it with their value per currency.
create or replace function "better_supabase"."campaign_stats"(campaign uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_stats.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'campaignId', v_row."id",
    'status', v_row."status",
    'recipients', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id"),
    'byStatus', coalesce((select jsonb_object_agg(z.status, z.n) from (
      select y."status" as status, count(*) as n from "better_supabase"."campaign_recipients" y
      where y."campaign_id" = v_row."id" group by y."status") z), '{}'::jsonb),
    'opened', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."opened_at" is not null),
    'clicked', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."clicked_at" is not null),
    'replied', (select count(*) from "better_supabase"."campaign_recipients" y where y."campaign_id" = v_row."id" and y."replied_at" is not null),
    'conversions', (select count(*) from "better_supabase"."campaign_conversions" w where w."campaign_id" = v_row."id"),
    'conversionValue', coalesce((select jsonb_object_agg(z.currency, z.total) from (
      select w."currency" as currency, sum(w."value") as total from "better_supabase"."campaign_conversions" w
      where w."campaign_id" = v_row."id" and w."currency" is not null group by w."currency") z), '{}'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."campaign_stats"(uuid) from public, anon;
grant execute on function "better_supabase"."campaign_stats"(uuid) to authenticated, service_role;

-- A page of a campaign's recipients by id, optionally of one status.
create or replace function "better_supabase"."list_campaign_recipients"(campaign uuid, status text default null, max_count integer default null, after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = list_campaign_recipients.campaign;
  if v_row."id" is null or not coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false) then
    raise exception 'No campaign you can read has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'campaignId', y."campaign_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'address', y."address", 'status', y."status", 'reason', y."reason", 'provider', y."provider", 'providerMessageId', y."provider_message_id", 'error', y."error", 'sentAt', y."sent_at", 'openedAt', y."opened_at", 'clickedAt', y."clicked_at", 'repliedAt', y."replied_at") order by y."id")
    from (
      select z.* from "better_supabase"."campaign_recipients" z
      where z."campaign_id" = v_row."id"
        and (list_campaign_recipients.status is null or z."status" = list_campaign_recipients.status)
        and (list_campaign_recipients.after is null or z."id" > list_campaign_recipients.after)
      order by z."id"
      limit least(greatest(coalesce(list_campaign_recipients.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_campaign_recipients"(uuid, text, integer, uuid) to authenticated, service_role;

-- Holds an address back on a channel ('*' is every channel). Needs
-- campaigns.manage. An address already held keeps its first reason.
create or replace function "better_supabase"."add_campaign_suppression"(tenant uuid, address text, channel text default '*', reason text default 'manual', source text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(add_campaign_suppression.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', add_campaign_suppression.tenant, 'campaigns.manage'), false) then
    raise exception 'You need campaigns.manage to suppress an address' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if add_campaign_suppression.reason not in ('unsubscribed', 'bounce', 'complaint', 'manual') then
    raise exception 'reason must be unsubscribed, bounce, complaint or manual' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("org_id", "channel", "address", "reason", "source", "created_by")
  values (add_campaign_suppression.tenant, add_campaign_suppression.channel, v_address, add_campaign_suppression.reason, add_campaign_suppression.source, auth.uid())
  on conflict ("org_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."org_id" = add_campaign_suppression.tenant and x."channel" = add_campaign_suppression.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."add_campaign_suppression"(uuid, text, text, text, text) to authenticated, service_role;

-- Lifts a suppression. Needs campaigns.manage.
create or replace function "better_supabase"."remove_campaign_suppression"(suppression uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."campaign_suppressions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaign_suppressions" x where x."id" = remove_campaign_suppression.suppression for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."org_id", 'campaigns.manage'), false)) then
    raise exception 'You need campaigns.manage to lift a suppression' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  delete from "better_supabase"."campaign_suppressions" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."remove_campaign_suppression"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_campaign_suppression"(uuid) to authenticated, service_role;

-- A page of the suppressions of an organization, newest first, optionally of
-- one channel or one address. after is the last page's last id.
create or replace function "better_supabase"."list_campaign_suppressions"(tenant uuid, channel text default null, max_count integer default null, after uuid default null, address text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_campaign_suppressions.tenant, 'campaigns.read'), false) then
    raise exception 'You need campaigns.read to list suppressions' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'channel', y."channel", 'address', y."address", 'reason', y."reason", 'source', y."source", 'campaignId', y."campaign_id", 'createdAt', y."created_at") order by y."created_at" desc, y."id" desc)
    from (
      select z.* from "better_supabase"."campaign_suppressions" z
      where z."org_id" = list_campaign_suppressions.tenant
        and (list_campaign_suppressions.channel is null or z."channel" = list_campaign_suppressions.channel)
        and (list_campaign_suppressions.address is null or z."address" = lower(btrim(list_campaign_suppressions.address)))
        and ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after) is null or (z."created_at", z."id") < ((select w."created_at" from "better_supabase"."campaign_suppressions" w where w."id" = list_campaign_suppressions.after), coalesce(list_campaign_suppressions.after, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by z."created_at" desc, z."id" desc
      limit least(greatest(coalesce(list_campaign_suppressions.max_count, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) from public, anon;
grant execute on function "better_supabase"."list_campaign_suppressions"(uuid, text, integer, uuid, text) to authenticated, service_role;

-- Service role: claims the next recipients to send, at most max_count per
-- campaign and within each campaign's throttle_per_minute. Due scheduled
-- campaigns start sending. A recipient whose address is suppressed (on the
-- campaign's channel or on every channel) or whose record has no consent for
-- the campaign's purpose is skipped with an event instead of claimed. Returns
-- the claimed recipients with their campaign's message.
create or replace function "better_supabase"."claim_campaign_batch"(campaign uuid default null, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_camp "better_supabase"."campaigns";
  v_rec "better_supabase"."campaign_recipients";
  v_out jsonb := '[]'::jsonb;
  v_budget integer;
begin
  for v_camp in
    select * from "better_supabase"."campaigns" x
    where x."status" in ('scheduled', 'sending')
      and coalesce(x."scheduled_at", now()) <= now()
      and (claim_campaign_batch.campaign is null or x."id" = claim_campaign_batch.campaign)
    order by coalesce(x."scheduled_at", x."launched_at"), x."id"
    limit 25
    for update skip locked
  loop
    if v_camp."status" = 'scheduled' then
      update "better_supabase"."campaigns" x set "status" = 'sending', "updated_at" = now() where x."id" = v_camp."id";
    end if;
    v_budget := least(
      least(greatest(coalesce(claim_campaign_batch.max_count, 50), 1), 500),
      v_camp."throttle_per_minute" - (
        select count(*) from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."claimed_at" > now() - interval '1 minute'
      )::integer
    );
    if v_budget > 0 then
      for v_rec in
        select * from "better_supabase"."campaign_recipients" y
        where y."campaign_id" = v_camp."id" and y."status" = 'queued'
        order by y."id"
        limit v_budget
        for update skip locked
      loop
        if exists (
          select 1 from "better_supabase"."campaign_suppressions" z
          where z."org_id" = v_rec."org_id" and z."address" = v_rec."address"
            and z."channel" in ('*', v_camp."channel")
        ) then
          update "better_supabase"."campaign_recipients" y set "status" = 'skipped', "reason" = 'suppressed', "updated_at" = now()
          where y."id" = v_rec."id" returning * into v_rec;
          null;
          continue;
        end if;
        update "better_supabase"."campaign_recipients" y set "status" = 'sending', "claimed_at" = now(), "updated_at" = now()
        where y."id" = v_rec."id" returning * into v_rec;
        v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at") || jsonb_build_object(
          'channel', v_camp."channel", 'campaignKey', v_camp."key", 'subjectLine', v_camp."subject_line",
          'bodyText', v_camp."body_text", 'bodyHtml', v_camp."body_html", 'organizationId', v_camp."org_id",
          'variables', v_rec."variables"));
      end loop;
    end if;
    perform "better_supabase"."campaign_settle"(v_camp."id");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_campaign_batch"(uuid, integer) to service_role;

-- Service role: records how a claimed recipient went. status is sent or
-- failed. Settles the campaign when it was the last one.
create or replace function "better_supabase"."record_campaign_delivery"(recipient uuid, status text, provider_message_id text default null, provider text default null, error text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec "better_supabase"."campaign_recipients";
begin
  if record_campaign_delivery.status not in ('sent', 'failed') then
    raise exception 'status must be sent or failed' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  update "better_supabase"."campaign_recipients" y set
    "status" = record_campaign_delivery.status,
    "provider" = record_campaign_delivery.provider,
    "provider_message_id" = record_campaign_delivery.provider_message_id,
    "error" = left(record_campaign_delivery.error, 2000),
    "sent_at" = case when record_campaign_delivery.status = 'sent' then now() end,
    "updated_at" = now()
  where y."id" = record_campaign_delivery.recipient and y."status" = 'sending'
  returning * into v_rec;
  if v_rec."id" is null then
    return null;
  end if;
  perform "better_supabase"."campaign_settle"(v_rec."campaign_id");
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_delivery"(uuid, text, text, text, text) to service_role;

-- Service role: applies a provider's feedback on a sent message, found by the
-- provider and its message id. kind is bounce, complaint, unsubscribe, open,
-- click or reply. A bounce or an unsubscribe suppresses the address on the
-- campaign's channel and a complaint on every channel. Returns the recipient,
-- or null when no recipient has the message.
create or replace function "better_supabase"."record_campaign_feedback"(provider text, message_id text, kind text, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_camp "better_supabase"."campaigns";
  v_supp "better_supabase"."campaign_suppressions";
  v_event text;
  v_reason text;
  v_status text;
begin
  if record_campaign_feedback.kind not in ('bounce', 'complaint', 'unsubscribe', 'open', 'click', 'reply') then
    raise exception 'kind must be bounce, complaint, unsubscribe, open, click or reply' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select * into v_rec from "better_supabase"."campaign_recipients" y
  where y."provider" = record_campaign_feedback.provider and y."provider_message_id" = record_campaign_feedback.message_id
  order by y."sent_at" desc nulls last limit 1 for update;
  if v_rec."id" is null then
    return null;
  end if;
  select * into v_camp from "better_supabase"."campaigns" x where x."id" = v_rec."campaign_id";
  if record_campaign_feedback.kind in ('open', 'click', 'reply') then
    update "better_supabase"."campaign_recipients" y set
      "opened_at" = case when record_campaign_feedback.kind in ('open', 'click', 'reply') then coalesce(y."opened_at", now()) else y."opened_at" end,
      "clicked_at" = case when record_campaign_feedback.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
      "replied_at" = case when record_campaign_feedback.kind = 'reply' then coalesce(y."replied_at", now()) else y."replied_at" end,
      "updated_at" = now()
    where y."id" = v_rec."id"
    returning * into v_rec;
    return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
  end if;
  v_status := case record_campaign_feedback.kind when 'bounce' then 'bounced' when 'complaint' then 'complained' else 'unsubscribed' end;
  v_event := 'campaign_recipient.' || v_status;
  v_reason := case record_campaign_feedback.kind when 'bounce' then 'bounce' when 'complaint' then 'complaint' else 'unsubscribed' end;
  update "better_supabase"."campaign_recipients" y set "status" = v_status, "reason" = v_reason, "updated_at" = now()
  where y."id" = v_rec."id"
  returning * into v_rec;
  if v_rec."address" is not null then
    insert into "better_supabase"."campaign_suppressions" ("org_id", "channel", "address", "reason", "source", "campaign_id", "detail")
    values (v_rec."org_id", case when record_campaign_feedback.kind = 'complaint' then '*' else v_camp."channel" end, v_rec."address", v_reason, 'provider:' || record_campaign_feedback.provider, v_camp."id", coalesce(record_campaign_feedback.detail, '{}'::jsonb))
    on conflict ("org_id", "channel", "address") do nothing
    returning * into v_supp;
    if v_supp."id" is not null then
      null;
    end if;
  end if;
  if v_status = 'bounced' then
    null;
  elsif v_status = 'complained' then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_rec."id", 'campaignId', v_rec."campaign_id", 'subjectType', v_rec."subject_type", 'subjectId', v_rec."subject_id", 'address', v_rec."address", 'status', v_rec."status", 'reason', v_rec."reason", 'provider', v_rec."provider", 'providerMessageId', v_rec."provider_message_id", 'error', v_rec."error", 'sentAt', v_rec."sent_at", 'openedAt', v_rec."opened_at", 'clickedAt', v_rec."clicked_at", 'repliedAt', v_rec."replied_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_campaign_feedback"(text, text, text, jsonb) to service_role;

-- Service role: an address unsubscribed itself, for example through a one-click
-- link. It is suppressed on the channel ('*' for every one) and the campaign,
-- when known, is credited with the unsubscribe.
create or replace function "better_supabase"."unsubscribe_campaign_address"(tenant uuid, address text, channel text default '*', campaign uuid default null, source text default 'unsubscribe')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaign_suppressions";
  v_address text := lower(btrim(unsubscribe_campaign_address.address));
begin
  if v_address is null or v_address = '' or length(v_address) > 320 then
    raise exception 'address must be 1 to 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if unsubscribe_campaign_address.channel not in ('*', 'email', 'sms', 'whatsapp') then
    raise exception 'channel must be *, email, sms or whatsapp' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  insert into "better_supabase"."campaign_suppressions" ("org_id", "channel", "address", "reason", "source", "campaign_id")
  values (unsubscribe_campaign_address.tenant, unsubscribe_campaign_address.channel, v_address, 'unsubscribed', left(unsubscribe_campaign_address.source, 100), unsubscribe_campaign_address.campaign)
  on conflict ("org_id", "channel", "address") do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_suppressions" x
    where x."org_id" = unsubscribe_campaign_address.tenant and x."channel" = unsubscribe_campaign_address.channel and x."address" = v_address;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'channel', v_row."channel", 'address', v_row."address", 'reason', v_row."reason", 'source', v_row."source", 'campaignId', v_row."campaign_id", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."unsubscribe_campaign_address"(uuid, text, text, uuid, text) to service_role;

-- Credits a conversion (an order, a signup, a payment) to the last campaign
-- that reached the record: the record's most recent sent recipient within
-- window_days, of the campaign key when given. reference makes a retry a no-op.
-- Returns the conversion, or null when no campaign reached the record. Needs
-- campaigns.write, or the service role.
create or replace function "better_supabase"."record_campaign_conversion"(tenant uuid, subject_type text, subject_id text, reference text default null, value bigint default null, currency text default null, campaign_key text default null, window_days integer default 30, detail jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rec "better_supabase"."campaign_recipients";
  v_row "better_supabase"."campaign_conversions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_campaign_conversion.tenant, 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to record a conversion' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if (record_campaign_conversion.value is null) <> (record_campaign_conversion.currency is null) then
    raise exception 'value and currency go together' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select y.* into v_rec from "better_supabase"."campaign_recipients" y
  join "better_supabase"."campaigns" x on x."id" = y."campaign_id"
  where y."org_id" = record_campaign_conversion.tenant
    and y."subject_type" = record_campaign_conversion.subject_type
    and y."subject_id" = record_campaign_conversion.subject_id
    and y."sent_at" is not null
    and y."sent_at" >= now() - make_interval(days => greatest(coalesce(record_campaign_conversion.window_days, 30), 1))
    and (record_campaign_conversion.campaign_key is null or x."key" = record_campaign_conversion.campaign_key)
  order by y."sent_at" desc, y."id" desc
  limit 1;
  if v_rec."id" is null then
    return null;
  end if;
  insert into "better_supabase"."campaign_conversions" ("campaign_id", "recipient_id", "org_id", "subject_type", "subject_id", "reference", "value", "currency", "detail")
  values (v_rec."campaign_id", v_rec."id", v_rec."org_id", v_rec."subject_type", v_rec."subject_id", record_campaign_conversion.reference, record_campaign_conversion.value, upper(record_campaign_conversion.currency), coalesce(record_campaign_conversion.detail, '{}'::jsonb))
  on conflict ("campaign_id", "reference") where "reference" is not null do nothing
  returning * into v_row;
  if v_row."id" is null then
    select * into v_row from "better_supabase"."campaign_conversions" w
    where w."campaign_id" = v_rec."campaign_id" and w."reference" = record_campaign_conversion.reference;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'campaignId', v_row."campaign_id", 'recipientId', v_row."recipient_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'reference', v_row."reference", 'value', v_row."value", 'currency', v_row."currency", 'occurredAt', v_row."occurred_at");
end;
$$;
revoke execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) from public, anon;
grant execute on function "better_supabase"."record_campaign_conversion"(uuid, text, text, text, bigint, text, text, integer, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."campaigns" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaigns" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaigns" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaigns" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_recipients" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_recipients" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_recipients" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_recipients" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_suppressions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_suppressions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_suppressions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_suppressions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_conversions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_conversions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_conversions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_conversions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."campaign_test_sends" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('campaigns.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."campaign_test_sends" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."campaign_test_sends" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."campaign_test_sends" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "campaign_conversions_tenant_idx" on "better_supabase"."campaign_conversions" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."campaigns"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."campaign_recipients"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_198_campaigns.sql
-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
