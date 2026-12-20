-- ==== alone: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:e6c4ca29fcfcc7b5fdf9d6adafaffd516d095a06158fec1aefb10bdadeb89383
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
create table "better_supabase"."phone_numbers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "e164" text not null constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$'),
  "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200),
  "provider" text not null constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200),
  "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$'),
  "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always')),
  "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("e164")
);
create index phone_numbers_tenant_idx on "better_supabase"."phone_numbers" ("tenant_id", "id");
alter table "better_supabase"."phone_numbers" enable row level security;
revoke all on "better_supabase"."phone_numbers" from public, anon, authenticated;
grant select on "better_supabase"."phone_numbers" to authenticated;
grant all on "better_supabase"."phone_numbers" to service_role;
create table "better_supabase"."calls" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "direction" text not null constraint bsb_calls_direction_check check ("direction" in ('in', 'out')),
  "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  "from_number" text not null constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40),
  "to_number" text not null constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40),
  "number_id" uuid references "better_supabase"."phone_numbers" ("id") on delete set null,
  "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text,
  "user_id" uuid references auth.users (id) on delete set null,
  "started_at" timestamptz not null default now(),
  "answered_at" timestamptz,
  "ended_at" timestamptz,
  "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0),
  "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://'),
  "recording_consent" boolean not null default false,
  "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000),
  "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000),
  "provider" text not null constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_call_id" text not null constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_calls_check check (("subject_type" is null) = ("subject_id" is null)),
  unique ("tenant_id", "provider", "provider_call_id")
);
create index calls_started_idx on "better_supabase"."calls" ("tenant_id", "started_at" desc, "id" desc);
create index calls_subject_idx on "better_supabase"."calls" ("tenant_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index calls_number_idx on "better_supabase"."calls" ("number_id") where "number_id" is not null;
create index calls_user_idx on "better_supabase"."calls" ("user_id") where "user_id" is not null;
alter table "better_supabase"."calls" enable row level security;
revoke all on "better_supabase"."calls" from public, anon, authenticated;
grant select on "better_supabase"."calls" to authenticated;
grant all on "better_supabase"."calls" to service_role;
create policy bsb_phone_numbers_read on "better_supabase"."phone_numbers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_read on "better_supabase"."calls"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "better_supabase"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."phone_numbers";
  v_row "better_supabase"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."phone_numbers" x
    where x."id" = v_id and x."tenant_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."phone_numbers" ("tenant_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "better_supabase"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "better_supabase"."phone_numbers" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_phone_number"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "better_supabase"."phone_numbers" x where x."tenant_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "better_supabase"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "better_supabase"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "better_supabase"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "better_supabase"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."tenant_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."tenant_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "better_supabase"."calls" x
  where x."tenant_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."calls" ("tenant_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    null;
  else
    update "better_supabase"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      null;
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      null;
    elsif v_row."status" in ('missed', 'voicemail') then
      null;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "better_supabase"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "better_supabase"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "better_supabase"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "better_supabase"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "better_supabase"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
$$;
revoke execute on function "better_supabase"."get_call"(uuid) from public, anon;
grant execute on function "better_supabase"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "better_supabase"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "better_supabase"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "better_supabase"."calls_of"(text, text, integer) from public, anon;
grant execute on function "better_supabase"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."calls" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."calls" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."calls" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."calls" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."phone_numbers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."phone_numbers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."phone_numbers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."phone_numbers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:28cb5d6f5238e1944b51b510227c6d7d18ebddee0e8b5f0948d6d51fcfe6628c
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
create table "better_supabase"."phone_numbers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "e164" text not null constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$'),
  "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200),
  "provider" text not null constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200),
  "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$'),
  "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always')),
  "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("e164")
);
create index phone_numbers_tenant_idx on "better_supabase"."phone_numbers" ("tenant_id", "id");
alter table "better_supabase"."phone_numbers" enable row level security;
revoke all on "better_supabase"."phone_numbers" from public, anon, authenticated;
grant select on "better_supabase"."phone_numbers" to authenticated;
grant all on "better_supabase"."phone_numbers" to service_role;
create table "better_supabase"."calls" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "direction" text not null constraint bsb_calls_direction_check check ("direction" in ('in', 'out')),
  "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  "from_number" text not null constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40),
  "to_number" text not null constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40),
  "number_id" uuid references "better_supabase"."phone_numbers" ("id") on delete set null,
  "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text,
  "user_id" uuid references auth.users (id) on delete set null,
  "started_at" timestamptz not null default now(),
  "answered_at" timestamptz,
  "ended_at" timestamptz,
  "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0),
  "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://'),
  "recording_consent" boolean not null default false,
  "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000),
  "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000),
  "provider" text not null constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_call_id" text not null constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_calls_check check (("subject_type" is null) = ("subject_id" is null)),
  unique ("tenant_id", "provider", "provider_call_id")
);
create index calls_started_idx on "better_supabase"."calls" ("tenant_id", "started_at" desc, "id" desc);
create index calls_subject_idx on "better_supabase"."calls" ("tenant_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index calls_number_idx on "better_supabase"."calls" ("number_id") where "number_id" is not null;
create index calls_user_idx on "better_supabase"."calls" ("user_id") where "user_id" is not null;
alter table "better_supabase"."calls" enable row level security;
revoke all on "better_supabase"."calls" from public, anon, authenticated;
grant select on "better_supabase"."calls" to authenticated;
grant all on "better_supabase"."calls" to service_role;
create policy bsb_phone_numbers_read on "better_supabase"."phone_numbers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_read on "better_supabase"."calls"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "better_supabase"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."phone_numbers";
  v_row "better_supabase"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."phone_numbers" x
    where x."id" = v_id and x."tenant_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."phone_numbers" ("tenant_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    perform "better_supabase".emit_event(
    'phone_number.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status"),
    'phone-numbers/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/telephony'
  );
  perform better_supabase.audit_event(
    event_type => 'phone_number.created',
    category => 'data',
    target_type => 'phone_number',
    record_id => v_row."id"::text,
    target_label => v_row."e164",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status")
  );
  else
    update "better_supabase"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'phone_number.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status"),
    'phone-numbers/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/telephony'
  );
  perform better_supabase.audit_event(
    event_type => 'phone_number.updated',
    category => 'data',
    target_type => 'phone_number',
    record_id => v_row."id"::text,
    target_label => v_row."e164",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "better_supabase"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "better_supabase"."phone_numbers" x where x."id" = v_row."id";
  perform "better_supabase".emit_event(
    'phone_number.deleted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status"),
    'phone-numbers/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/telephony'
  );
  perform better_supabase.audit_event(
    event_type => 'phone_number.deleted',
    category => 'data',
    target_type => 'phone_number',
    record_id => v_row."id"::text,
    target_label => v_row."e164",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'recordingMode', v_row."recording_mode", 'status', v_row."status")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_phone_number"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "better_supabase"."phone_numbers" x where x."tenant_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "better_supabase"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "better_supabase"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "better_supabase"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "better_supabase"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."tenant_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."tenant_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "better_supabase"."calls" x
  where x."tenant_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."calls" ("tenant_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    perform "better_supabase".emit_event(
    'call.started',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'durationSeconds', v_row."duration_seconds", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'calls/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/telephony'
  );
  else
    update "better_supabase"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      perform "better_supabase".emit_event(
    'call.linked',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'durationSeconds', v_row."duration_seconds", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'calls/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    'call.linked:' || v_row."id"::text || ':' || coalesce(v_row."subject_id", ''),
    'better-supabase/telephony'
  );
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      perform "better_supabase".emit_event(
    'call.completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'durationSeconds', v_row."duration_seconds", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'calls/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    'call.completed:' || v_row."id"::text || ':' || coalesce(v_row."subject_id", ''),
    'better-supabase/telephony'
  );
    elsif v_row."status" in ('missed', 'voicemail') then
      perform "better_supabase".emit_event(
    'call.missed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'durationSeconds', v_row."duration_seconds", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'calls/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    'call.missed:' || v_row."id"::text || ':' || coalesce(v_row."subject_id", ''),
    'better-supabase/telephony'
  );
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "better_supabase"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "better_supabase"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "better_supabase"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "better_supabase"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "better_supabase"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    perform "better_supabase".emit_event(
    'call.linked',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'durationSeconds', v_row."duration_seconds", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'calls/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    'call.linked:' || v_row."id"::text || ':' || coalesce(v_row."subject_id", ''),
    'better-supabase/telephony'
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
$$;
revoke execute on function "better_supabase"."get_call"(uuid) from public, anon;
grant execute on function "better_supabase"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "better_supabase"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "better_supabase"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "better_supabase"."calls_of"(text, text, integer) from public, anon;
grant execute on function "better_supabase"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."calls" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."calls" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."calls" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."calls" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."phone_numbers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."phone_numbers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."phone_numbers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."phone_numbers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.calls deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"call","event_prefix":"call"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.phone_numbers deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"phone_number","event_prefix":"phone_number"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:498fb92cce12117575565e4ee2773b4cd19ed030f50740c3cc2ea0bb023a18a6
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
create table "app_private"."phone_numbers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "e164" text not null constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$'),
  "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200),
  "provider" text not null constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200),
  "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$'),
  "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always')),
  "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("e164")
);
create index phone_numbers_tenant_idx on "app_private"."phone_numbers" ("tenant_id", "id");
alter table "app_private"."phone_numbers" enable row level security;
revoke all on "app_private"."phone_numbers" from public, anon, authenticated;
grant select on "app_private"."phone_numbers" to authenticated;
grant all on "app_private"."phone_numbers" to service_role;
create table "app_private"."calls" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "direction" text not null constraint bsb_calls_direction_check check ("direction" in ('in', 'out')),
  "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  "from_number" text not null constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40),
  "to_number" text not null constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40),
  "number_id" uuid references "app_private"."phone_numbers" ("id") on delete set null,
  "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text,
  "user_id" uuid references auth.users (id) on delete set null,
  "started_at" timestamptz not null default now(),
  "answered_at" timestamptz,
  "ended_at" timestamptz,
  "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0),
  "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://'),
  "recording_consent" boolean not null default false,
  "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000),
  "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000),
  "provider" text not null constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_call_id" text not null constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_calls_check check (("subject_type" is null) = ("subject_id" is null)),
  unique ("tenant_id", "provider", "provider_call_id")
);
create index calls_started_idx on "app_private"."calls" ("tenant_id", "started_at" desc, "id" desc);
create index calls_subject_idx on "app_private"."calls" ("tenant_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index calls_number_idx on "app_private"."calls" ("number_id") where "number_id" is not null;
create index calls_user_idx on "app_private"."calls" ("user_id") where "user_id" is not null;
alter table "app_private"."calls" enable row level security;
revoke all on "app_private"."calls" from public, anon, authenticated;
grant select on "app_private"."calls" to authenticated;
grant all on "app_private"."calls" to service_role;
create policy bsb_phone_numbers_read on "app_private"."phone_numbers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_read on "app_private"."calls"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "app_private"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "app_private"."phone_numbers";
  v_row "app_private"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "app_private"."phone_numbers" x
    where x."id" = v_id and x."tenant_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "app_private"."phone_numbers" ("tenant_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    null;
  else
    update "app_private"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "app_private"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "app_private"."phone_numbers" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_phone_number"(uuid) from public, anon;
grant execute on function "app_private"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "app_private"."phone_numbers" x where x."tenant_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "app_private"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "app_private"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "app_private"."calls";
  v_row "app_private"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "app_private"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "app_private"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."tenant_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."tenant_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "app_private"."calls" x
  where x."tenant_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "app_private"."calls" ("tenant_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    null;
  else
    update "app_private"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      null;
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      null;
    elsif v_row."status" in ('missed', 'voicemail') then
      null;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "app_private"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "app_private"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "app_private"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "app_private"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "app_private"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "app_private"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "app_private"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "app_private"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "app_private"."calls";
  v_row "app_private"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "app_private"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "app_private"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "app_private"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
$$;
revoke execute on function "app_private"."get_call"(uuid) from public, anon;
grant execute on function "app_private"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "app_private"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "app_private"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "app_private"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "app_private"."calls_of"(text, text, integer) from public, anon;
grant execute on function "app_private"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."calls" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."calls" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."calls" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."calls" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."phone_numbers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."phone_numbers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."phone_numbers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."phone_numbers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:f218e3f8fc4b4ef12a0b5dc51679f0f2d6d3e39417e9081c45d79a3f2055ac98
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
create table "better_supabase"."phone_numbers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "e164" text not null constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$'),
  "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200),
  "provider" text not null constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200),
  "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$'),
  "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always')),
  "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("e164")
);
create index phone_numbers_tenant_idx on "better_supabase"."phone_numbers" ("tenant_id", "id");
alter table "better_supabase"."phone_numbers" enable row level security;
revoke all on "better_supabase"."phone_numbers" from public, anon, authenticated;
grant select on "better_supabase"."phone_numbers" to authenticated;
grant all on "better_supabase"."phone_numbers" to service_role;
create table "better_supabase"."calls" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "direction" text not null constraint bsb_calls_direction_check check ("direction" in ('in', 'out')),
  "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  "from_number" text not null constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40),
  "to_number" text not null constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40),
  "number_id" uuid references "better_supabase"."phone_numbers" ("id") on delete set null,
  "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text,
  "user_id" uuid references auth.users (id) on delete set null,
  "started_at" timestamptz not null default now(),
  "answered_at" timestamptz,
  "ended_at" timestamptz,
  "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0),
  "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://'),
  "recording_consent" boolean not null default false,
  "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000),
  "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000),
  "provider" text not null constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_call_id" text not null constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_calls_check check (("subject_type" is null) = ("subject_id" is null)),
  unique ("tenant_id", "provider", "provider_call_id")
);
create index calls_started_idx on "better_supabase"."calls" ("tenant_id", "started_at" desc, "id" desc);
create index calls_subject_idx on "better_supabase"."calls" ("tenant_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index calls_number_idx on "better_supabase"."calls" ("number_id") where "number_id" is not null;
create index calls_user_idx on "better_supabase"."calls" ("user_id") where "user_id" is not null;
alter table "better_supabase"."calls" enable row level security;
revoke all on "better_supabase"."calls" from public, anon, authenticated;
grant select on "better_supabase"."calls" to authenticated;
grant all on "better_supabase"."calls" to service_role;
create policy bsb_phone_numbers_read on "better_supabase"."phone_numbers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_read on "better_supabase"."calls"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "better_supabase"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."phone_numbers";
  v_row "better_supabase"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."phone_numbers" x
    where x."id" = v_id and x."tenant_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."phone_numbers" ("tenant_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "better_supabase"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "better_supabase"."phone_numbers" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_phone_number"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "better_supabase"."phone_numbers" x where x."tenant_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "better_supabase"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "better_supabase"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "better_supabase"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "better_supabase"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."tenant_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."tenant_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "better_supabase"."calls" x
  where x."tenant_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."calls" ("tenant_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    null;
  else
    update "better_supabase"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      null;
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      null;
    elsif v_row."status" in ('missed', 'voicemail') then
      null;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "better_supabase"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "better_supabase"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "better_supabase"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "better_supabase"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "better_supabase"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
$$;
revoke execute on function "better_supabase"."get_call"(uuid) from public, anon;
grant execute on function "better_supabase"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "better_supabase"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "better_supabase"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "better_supabase"."calls_of"(text, text, integer) from public, anon;
grant execute on function "better_supabase"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."calls" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."calls" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."calls" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."calls" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."phone_numbers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."phone_numbers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."phone_numbers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."phone_numbers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.telephony.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_phone_number"($1, $2) $$;
revoke execute on function "api"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_phone_number"(number uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_phone_number"($1) $$;
revoke execute on function "api"."delete_phone_number"(uuid) from public, anon;
grant execute on function "api"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "api"."list_phone_numbers"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_phone_numbers"($1) $$;
revoke execute on function "api"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "api"."list_phone_numbers"(uuid) to authenticated, service_role;

create or replace function "api"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_call"($1, $2) $$;
revoke execute on function "api"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."record_call"(uuid, jsonb) to service_role;

create or replace function "api"."log_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."log_call"($1, $2) $$;
revoke execute on function "api"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "api"."log_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."update_call"(call uuid, patch jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_call"($1, $2) $$;
revoke execute on function "api"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_call"(call uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_call"($1) $$;
revoke execute on function "api"."get_call"(uuid) from public, anon;
grant execute on function "api"."get_call"(uuid) to authenticated, service_role;

create or replace function "api"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_calls"($1, $2) $$;
revoke execute on function "api"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_calls"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."calls_of"($1, $2, $3) $$;
revoke execute on function "api"."calls_of"(text, text, integer) from public, anon;
grant execute on function "api"."calls_of"(text, text, integer) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:a253320347b8b4b2be6aec1d3a0ed51e4c1c6a9773b87d723b0031acd96a1df2
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
-- better_supabase.phone_numbers is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."phone_numbers" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."phone_numbers" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."phone_numbers" add column if not exists "e164" text constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$');
alter table "better_supabase"."phone_numbers" add column if not exists "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200);
alter table "better_supabase"."phone_numbers" add column if not exists "provider" text constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100);
alter table "better_supabase"."phone_numbers" add column if not exists "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200);
alter table "better_supabase"."phone_numbers" add column if not exists "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$');
alter table "better_supabase"."phone_numbers" add column if not exists "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always'));
alter table "better_supabase"."phone_numbers" add column if not exists "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled'));
alter table "better_supabase"."phone_numbers" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."phone_numbers" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "phone_numbers_id_idx" on "better_supabase"."phone_numbers" ("id");
create index if not exists phone_numbers_tenant_idx on "better_supabase"."phone_numbers" ("tenant_id", "id");
alter table "better_supabase"."phone_numbers" enable row level security;
grant select on "better_supabase"."phone_numbers" to authenticated;
grant all on "better_supabase"."phone_numbers" to service_role;
-- better_supabase.calls is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."calls" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."calls" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."calls" add column if not exists "direction" text constraint bsb_calls_direction_check check ("direction" in ('in', 'out'));
alter table "better_supabase"."calls" add column if not exists "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled'));
alter table "better_supabase"."calls" add column if not exists "from_number" text constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40);
alter table "better_supabase"."calls" add column if not exists "to_number" text constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40);
alter table "better_supabase"."calls" add column if not exists "number_id" uuid references "better_supabase"."phone_numbers" ("id") on delete set null;
alter table "better_supabase"."calls" add column if not exists "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."calls" add column if not exists "subject_id" text;
alter table "better_supabase"."calls" add column if not exists "user_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."calls" add column if not exists "started_at" timestamptz not null default now();
alter table "better_supabase"."calls" add column if not exists "answered_at" timestamptz;
alter table "better_supabase"."calls" add column if not exists "ended_at" timestamptz;
alter table "better_supabase"."calls" add column if not exists "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0);
alter table "better_supabase"."calls" add column if not exists "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://');
alter table "better_supabase"."calls" add column if not exists "recording_consent" boolean not null default false;
alter table "better_supabase"."calls" add column if not exists "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000);
alter table "better_supabase"."calls" add column if not exists "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000);
alter table "better_supabase"."calls" add column if not exists "provider" text constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100);
alter table "better_supabase"."calls" add column if not exists "provider_call_id" text constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200);
alter table "better_supabase"."calls" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."calls" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "calls_id_idx" on "better_supabase"."calls" ("id");
create index if not exists calls_started_idx on "better_supabase"."calls" ("tenant_id", "started_at" desc, "id" desc);
create index if not exists calls_subject_idx on "better_supabase"."calls" ("tenant_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index if not exists calls_number_idx on "better_supabase"."calls" ("number_id") where "number_id" is not null;
create index if not exists calls_user_idx on "better_supabase"."calls" ("user_id") where "user_id" is not null;
alter table "better_supabase"."calls" enable row level security;
grant select on "better_supabase"."calls" to authenticated;
grant all on "better_supabase"."calls" to service_role;
create policy bsb_phone_numbers_select on "better_supabase"."phone_numbers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_select on "better_supabase"."calls"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "better_supabase"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."phone_numbers";
  v_row "better_supabase"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."phone_numbers" x
    where x."id" = v_id and x."tenant_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."phone_numbers" ("tenant_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "better_supabase"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "better_supabase"."phone_numbers" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_phone_number"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "better_supabase"."phone_numbers" x where x."tenant_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "better_supabase"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "better_supabase"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "better_supabase"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "better_supabase"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."tenant_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."tenant_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "better_supabase"."calls" x
  where x."tenant_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."calls" ("tenant_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    null;
  else
    update "better_supabase"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      null;
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      null;
    elsif v_row."status" in ('missed', 'voicemail') then
      null;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "better_supabase"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "better_supabase"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "better_supabase"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "better_supabase"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "better_supabase"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
$$;
revoke execute on function "better_supabase"."get_call"(uuid) from public, anon;
grant execute on function "better_supabase"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "better_supabase"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."calls" x
      where x."tenant_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "better_supabase"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."tenant_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "better_supabase"."calls_of"(text, text, integer) from public, anon;
grant execute on function "better_supabase"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."calls" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."calls" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."calls" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."calls" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."phone_numbers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."phone_numbers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."phone_numbers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."phone_numbers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block telephony@1 managed
-- @bsb-hash sha256:e8ceb0f1bc389bd7a0975060eb9b9375bd8cef3f3891a2fd735d0aefd6a9628f
-- Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Telephony: the organization's phone numbers and a call log fed by a
-- provider's webhooks or logged by hand, each call linked to the contact or
-- record whose phone matches, with recording kept only as the number's mode and
-- the caller's consent allow.
create table "better_supabase"."phone_numbers" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "e164" text not null constraint bsb_phone_numbers_e164_check check ("e164" ~ '^\+[1-9][0-9]{6,14}$'),
  "label" text constraint bsb_phone_numbers_label_check check (length("label") <= 200),
  "provider" text not null constraint bsb_phone_numbers_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_ref" text constraint bsb_phone_numbers_provider_ref_check check (length("provider_ref") <= 200),
  "forward_to" text constraint bsb_phone_numbers_forward_to_check check ("forward_to" ~ '^\+[1-9][0-9]{6,14}$'),
  "recording_mode" text not null default 'off' constraint bsb_phone_numbers_recording_mode_check check ("recording_mode" in ('off', 'consent', 'always')),
  "status" text not null default 'active' constraint bsb_phone_numbers_status_check check ("status" in ('active', 'disabled')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("e164")
);
create index phone_numbers_tenant_idx on "better_supabase"."phone_numbers" ("org_id", "id");
alter table "better_supabase"."phone_numbers" enable row level security;
revoke all on "better_supabase"."phone_numbers" from public, anon, authenticated;
grant select on "better_supabase"."phone_numbers" to authenticated;
grant all on "better_supabase"."phone_numbers" to service_role;
create table "better_supabase"."calls" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "direction" text not null constraint bsb_calls_direction_check check ("direction" in ('in', 'out')),
  "status" text not null default 'ringing' constraint bsb_calls_status_check check ("status" in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')),
  "from_number" text not null constraint bsb_calls_from_number_check check (length("from_number") >= 1 and length("from_number") <= 40),
  "to_number" text not null constraint bsb_calls_to_number_check check (length("to_number") >= 1 and length("to_number") <= 40),
  "number_id" uuid references "better_supabase"."phone_numbers" ("id") on delete set null,
  "subject_type" text constraint bsb_calls_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text,
  "user_id" uuid references auth.users (id) on delete set null,
  "started_at" timestamptz not null default now(),
  "answered_at" timestamptz,
  "ended_at" timestamptz,
  "duration_seconds" integer constraint bsb_calls_duration_seconds_check check ("duration_seconds" >= 0),
  "recording_path" text constraint bsb_calls_recording_path_check check ("recording_path" !~* '^[a-z][a-z0-9+.-]*://'),
  "recording_consent" boolean not null default false,
  "transcript" text constraint bsb_calls_transcript_check check (length("transcript") <= 200000),
  "summary" text constraint bsb_calls_summary_check check (length("summary") <= 10000),
  "provider" text not null constraint bsb_calls_provider_check check (length("provider") >= 1 and length("provider") <= 100),
  "provider_call_id" text not null constraint bsb_calls_provider_call_id_check check (length("provider_call_id") >= 1 and length("provider_call_id") <= 200),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_calls_check check (("subject_type" is null) = ("subject_id" is null)),
  unique ("org_id", "provider", "provider_call_id")
);
create index calls_started_idx on "better_supabase"."calls" ("org_id", "started_at" desc, "id" desc);
create index calls_subject_idx on "better_supabase"."calls" ("org_id", "subject_type", "subject_id", "started_at" desc) where "subject_id" is not null;
create index calls_number_idx on "better_supabase"."calls" ("number_id") where "number_id" is not null;
create index calls_user_idx on "better_supabase"."calls" ("user_id") where "user_id" is not null;
alter table "better_supabase"."calls" enable row level security;
revoke all on "better_supabase"."calls" from public, anon, authenticated;
grant select on "better_supabase"."calls" to authenticated;
grant all on "better_supabase"."calls" to service_role;
create policy bsb_phone_numbers_read on "better_supabase"."phone_numbers"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));
create policy bsb_calls_read on "better_supabase"."calls"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))));

-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function "better_supabase"."upsert_phone_number"(tenant uuid, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."phone_numbers";
  v_row "better_supabase"."phone_numbers";
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_phone_number.tenant, 'telephony.manage'), false) then
    raise exception 'You need telephony.manage to save a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    raise exception 'number must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."phone_numbers" x
    where x."id" = v_id and x."org_id" = upsert_phone_number.tenant for update;
    if v_old."id" is null then
      raise exception 'No phone number in this organization has this id' using errcode = 'P0002', hint = 'CALL_NUMBER_NOT_FOUND';
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old."updated_at" is distinct from (number ->> 'expectedVersion')::timestamptz then
      raise exception 'the phone number changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."phone_numbers" ("org_id", "e164", "label", "provider", "provider_ref", "forward_to", "recording_mode", "status")
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."phone_numbers" x set
      "e164" = coalesce(number ->> 'e164', x."e164"),
      "label" = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x."label" end,
      "provider" = coalesce(number ->> 'provider', x."provider"),
      "provider_ref" = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x."provider_ref" end,
      "forward_to" = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x."forward_to" end,
      "recording_mode" = coalesce(number ->> 'recordingMode', x."recording_mode"),
      "status" = coalesce(number ->> 'status', x."status"),
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'e164', v_row."e164", 'label', v_row."label", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'forwardTo', v_row."forward_to", 'recordingMode', v_row."recording_mode", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when unique_violation then
    raise exception 'This phone number is already registered' using errcode = '23505', hint = 'CALL_NUMBER_TAKEN';
  when check_violation then
    raise exception 'A phone number needs an E.164 number, a provider and a valid recording mode' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_phone_number"(uuid, jsonb) to authenticated, service_role;

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function "better_supabase"."delete_phone_number"(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."phone_numbers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."phone_numbers" x where x."id" = delete_phone_number.number for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."org_id", 'telephony.read'), false)) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."org_id", 'telephony.manage'), false)) then
    raise exception 'You need telephony.manage to remove a phone number' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  delete from "better_supabase"."phone_numbers" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_phone_number"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_phone_number"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_phone_numbers"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', list_phone_numbers.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list phone numbers' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'e164', x."e164", 'label', x."label", 'provider', x."provider", 'providerRef', x."provider_ref", 'forwardTo', x."forward_to", 'recordingMode', x."recording_mode", 'status', x."status", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."e164")
    from "better_supabase"."phone_numbers" x where x."org_id" = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_phone_numbers"(uuid) from public, anon;
grant execute on function "better_supabase"."list_phone_numbers"(uuid) to authenticated, service_role;

-- The one way a call is written, for a provider's webhook (record_call) and
-- for a call logged by hand (log_call). call is { provider?, providerCallId?,
-- direction (in, out), status?, from, to, startedAt?, answeredAt?, endedAt?,
-- durationSeconds?, recordingPath?, recordingConsent?, transcript?, summary?,
-- subjectType?, subjectId? }. A call with the same provider and providerCallId
-- is updated, so a webhook can arrive twice. The organization is the one that
-- owns the call's own number when tenant is null. The other party's number is
-- matched to a record through options.parties unless the call names one. A
-- recording path is kept only when the number's recording mode and the call's
-- consent allow it.
create or replace function "better_supabase"."call_upsert"(tenant uuid, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := call_upsert.tenant;
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number "better_supabase"."phone_numbers";
  v_provider text := coalesce(nullif(call ->> 'provider', ''), 'manual');
  v_call_id text := coalesce(nullif(call ->> 'providerCallId', ''), gen_random_uuid()::text);
  v_status text;
  v_subject_type text;
  v_subject_id text;
  v_started timestamptz;
  v_answered timestamptz;
  v_ended timestamptz;
  v_duration integer;
  v_consent boolean;
  v_path text;
begin
  if jsonb_typeof(call) is distinct from 'object' then
    raise exception 'call must be an object' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    raise exception 'direction must be in or out' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_from = '' or v_to = '' then
    raise exception 'A call needs from and to numbers' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from "better_supabase"."phone_numbers" x
  where x."e164" = v_own and (v_tenant is null or x."org_id" = v_tenant);
  if v_tenant is null then
    v_tenant := v_number."org_id";
  end if;
  if v_tenant is null then
    raise exception 'No phone number of an organization matches the call''s own number' using errcode = 'P0002', hint = 'CALL_NUMBER_UNKNOWN';
  end if;
  select * into v_old from "better_supabase"."calls" x
  where x."org_id" = v_tenant and x."provider" = v_provider and x."provider_call_id" = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old."status", 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    raise exception 'status is not a call status' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old."started_at", now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old."answered_at");
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old."ended_at");
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old."duration_seconds",
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old."subject_type");
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old."subject_id");
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
  end if;

  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old."recording_consent", false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old."recording_path");
  if v_path is not null and (
    coalesce(v_number."recording_mode", 'off') = 'off'
    or (v_number."recording_mode" = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."calls" ("org_id", "direction", "status", "from_number", "to_number", "number_id", "subject_type", "subject_id", "user_id",
      "started_at", "answered_at", "ended_at", "duration_seconds", "recording_path", "recording_consent", "transcript", "summary", "provider", "provider_call_id")
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number."id", v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    null;
  else
    update "better_supabase"."calls" x set
      "status" = v_status, "number_id" = coalesce(v_number."id", x."number_id"),
      "subject_type" = v_subject_type, "subject_id" = v_subject_id,
      "started_at" = v_started, "answered_at" = v_answered, "ended_at" = v_ended, "duration_seconds" = v_duration,
      "recording_path" = v_path, "recording_consent" = v_consent,
      "transcript" = case when call ? 'transcript' then call ->> 'transcript' else x."transcript" end,
      "summary" = case when call ? 'summary' then call ->> 'summary' else x."summary" end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
    if v_old."subject_id" is null and v_row."subject_id" is not null then
      null;
    end if;
  end if;
  if v_row."status" in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') and (v_old."id" is null or v_old."status" not in ('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')) then
    if v_row."status" = 'completed' then
      null;
    elsif v_row."status" in ('missed', 'voicemail') then
      null;
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'The call has a value the call log refuses, such as a recording URL instead of a storage path' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."call_upsert"(uuid, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function "better_supabase"."record_call"(tenant uuid, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."call_upsert"(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
revoke execute on function "better_supabase"."record_call"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_call"(uuid, jsonb) to service_role;

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function "better_supabase"."log_call"(tenant uuid, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', log_call.tenant, 'telephony.write'), false) then
    raise exception 'You need telephony.write to log a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if log_call.tenant is null then
    raise exception 'tenant is required' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  return "better_supabase"."call_upsert"(log_call.tenant, log_call.call, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."log_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."log_call"(uuid, jsonb) to authenticated, service_role;

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function "better_supabase"."update_call"(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."calls";
  v_row "better_supabase"."calls";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."calls" x where x."id" = update_call.call for update;
  if v_old."id" is null then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."org_id", 'telephony.read'), false)) then
    raise exception 'No call has this id' using errcode = 'P0002', hint = 'CALL_NOT_FOUND';
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_old."org_id", 'telephony.write'), false)) then
    raise exception 'You need telephony.write to change a call' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old."updated_at" is distinct from (patch ->> 'expectedVersion')::timestamptz then
    raise exception 'the call changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  update "better_supabase"."calls" x set
    "summary" = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x."summary" end,
    "transcript" = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x."transcript" end,
    "subject_type" = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x."subject_type" end,
    "subject_id" = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x."subject_id" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  if v_row."subject_id" is not null and v_row."subject_id" is distinct from v_old."subject_id" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'direction', v_row."direction", 'status', v_row."status", 'fromNumber', v_row."from_number", 'toNumber', v_row."to_number", 'numberId', v_row."number_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'startedAt', v_row."started_at", 'answeredAt', v_row."answered_at", 'endedAt', v_row."ended_at", 'durationSeconds', v_row."duration_seconds", 'recordingPath', v_row."recording_path", 'recordingConsent', v_row."recording_consent", 'transcript', v_row."transcript", 'summary', v_row."summary", 'provider', v_row."provider", 'providerCallId', v_row."provider_call_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when check_violation then
  raise exception 'subjectType and subjectId go together' using errcode = '22023', hint = 'CALL_INVALID';
end;
$$;
revoke execute on function "better_supabase"."update_call"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_call"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_call"(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."calls" x
  where x."id" = get_call.call and coalesce(better_supabase.can('tenant', x."org_id", 'telephony.read'), false)
$$;
revoke execute on function "better_supabase"."get_call"(uuid) from public, anon;
grant execute on function "better_supabase"."get_call"(uuid) to authenticated, service_role;

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function "better_supabase"."page_calls"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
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
  if not coalesce(better_supabase.can('tenant', page_calls.tenant, 'telephony.read'), false) then
    raise exception 'You need telephony.read to list calls' using errcode = '42501', hint = 'CALL_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'direction') then
      raise exception 'facet is one of status, direction' using errcode = '22023', hint = 'CALL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'direction' then (x."direction")::text end) as v
      from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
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
      select 1 from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startedAt', 'durationSeconds') then
    raise exception 'sort is one of startedAt, durationSeconds' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          x."started_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."started_at" > (v_after ->> 0)::timestamptz)
            or (x."started_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."started_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."started_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (x."started_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."started_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (
          coalesce(x."duration_seconds", 0) >= (v_after ->> 0)::integer
          and (
            (coalesce(x."duration_seconds", 0) > (v_after ->> 0)::integer)
            or (coalesce(x."duration_seconds", 0) = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."duration_seconds", 0) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'durationSeconds' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CALL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'direction', x."direction", 'status', x."status", 'fromNumber', x."from_number", 'toNumber', x."to_number", 'numberId', x."number_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'startedAt', x."started_at", 'answeredAt', x."answered_at", 'endedAt', x."ended_at", 'durationSeconds', x."duration_seconds", 'recordingPath', x."recording_path", 'recordingConsent', x."recording_consent", 'transcript', x."transcript", 'summary', x."summary", 'provider', x."provider", 'providerCallId', x."provider_call_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."duration_seconds", 0))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
        and (v_after is null or (coalesce(x."duration_seconds", 0), x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by coalesce(x."duration_seconds", 0) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."calls" x
      where x."org_id" = page_calls.tenant
        and (
      not (
        v_filters -> 'callDirection' is not null
        and jsonb_typeof(v_filters -> 'callDirection') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'callDirection') = 'array'
          and jsonb_array_length(v_filters -> 'callDirection') = 0
        )
      )
      or (x."direction")::text = any((case
        when jsonb_typeof(v_filters -> 'callDirection') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'callDirection'))
        else array[v_filters ->> 'callDirection']
      end)::text[])
    )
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
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (v_search is null or x."from_number" ilike v_search or x."to_number" ilike v_search or x."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_calls"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_calls"(uuid, jsonb) to authenticated, service_role;

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function "better_supabase"."calls_of"(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'direction', y."direction", 'status', y."status", 'fromNumber', y."from_number", 'toNumber', y."to_number", 'numberId', y."number_id", 'subjectType', y."subject_type", 'subjectId', y."subject_id", 'userId', y."user_id", 'startedAt', y."started_at", 'answeredAt', y."answered_at", 'endedAt', y."ended_at", 'durationSeconds', y."duration_seconds", 'recordingPath', y."recording_path", 'recordingConsent', y."recording_consent", 'transcript', y."transcript", 'summary', y."summary", 'provider', y."provider", 'providerCallId', y."provider_call_id", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."started_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select x.* from "better_supabase"."calls" x
    where x."subject_type" = calls_of.subject_type and x."subject_id" = calls_of.subject_id
      and coalesce(better_supabase.can('tenant', x."org_id", 'telephony.read'), false)
    order by x."started_at" desc, x."id" desc
    limit least(greatest(coalesce(calls_of.max_count, 50), 1), 200)
  ) y
$$;
revoke execute on function "better_supabase"."calls_of"(text, text, integer) from public, anon;
grant execute on function "better_supabase"."calls_of"(text, text, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."calls" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."calls" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."calls" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."calls" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."phone_numbers" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('telephony.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."phone_numbers" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."phone_numbers" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."phone_numbers" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."calls"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."phone_numbers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_199_telephony.sql
-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
