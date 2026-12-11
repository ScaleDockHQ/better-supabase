import type { BlockSqlContext } from "../context.ts";
import type { TelephonyNames } from "./telephony-names.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { recordGuard } from "../record-guard.ts";
import { fail, pageSize, serviceGrant, userGrant } from "../shared.ts";

/** The `call.*` event of `row`, a calls row. */
function callRecord(
  ctx: BlockSqlContext,
  n: TelephonyNames,
  event: string,
  row: string,
  retries: boolean,
): string {
  return ctx.record({
    type: event,
    payload: `jsonb_build_object('organizationId', ${row}.${n.c("tenant")}, 'id', ${row}.${n.c("id")}, 'direction', ${row}.${n.c("direction")}, 'status', ${row}.${n.c("status")}, 'fromNumber', ${row}.${n.c("fromNumber")}, 'toNumber', ${row}.${n.c("toNumber")}, 'durationSeconds', ${row}.${n.c("durationSeconds")}, 'subjectType', ${row}.${n.c("subjectType")}, 'subjectId', ${row}.${n.c("subjectId")})`,
    subject: `'calls/' || ${row}.${n.c("id")}::text`,
    tenant: `${row}.${n.c("tenant")}::text`,
    ...(retries
      ? {
          key: `${sqlString(`${event}:`)} || ${row}.${n.c("id")}::text || ':' || coalesce(${row}.${n.c("subjectId")}, '')`,
        }
      : {}),
    audit: false,
  });
}

/** The `phone_number.*` event of `row`, a phone numbers row. */
function numberRecord(
  ctx: BlockSqlContext,
  n: TelephonyNames,
  event: string,
  row: string,
): string {
  return ctx.record({
    type: event,
    payload: `jsonb_build_object('organizationId', ${row}.${n.p("tenant")}, 'id', ${row}.${n.p("id")}, 'e164', ${row}.${n.p("e164")}, 'label', ${row}.${n.p("label")}, 'provider', ${row}.${n.p("provider")}, 'recordingMode', ${row}.${n.p("recordingMode")}, 'status', ${row}.${n.p("status")})`,
    subject: `'phone-numbers/' || ${row}.${n.p("id")}::text`,
    tenant: `${row}.${n.p("tenant")}::text`,
    audit: {
      category: "data",
      targetType: "phone_number",
      recordId: `${row}.${n.p("id")}::text`,
      targetLabel: `${row}.${n.p("e164")}`,
    },
  });
}

/** Looks the other party's number up in each configured subject table. */
function partyLookup(n: TelephonyNames, ctx: BlockSqlContext): string {
  return n.parties
    .map((party) => {
      const { subject } = party;
      const deletedAt = subject.config.deletedAt;

      const live =
        deletedAt === undefined ? "" : ` and s.${sqlIdent(deletedAt)} is null`;

      const match = party.columns
        .map(
          (column) =>
            `regexp_replace(s.${column}::text, '[^0-9+]', '', 'g') = v_other`,
        )
        .join(" or ");

      return `  if v_subject_id is null then
    select s.${subject.id}::text into v_subject_id from ${subject.qualified} s
    where ${ctx.scope.eq(`s.${subject.tenant ?? ""}`, "v_tenant")}${live} and (${match})
    order by s.${subject.id} limit 1;
    if v_subject_id is not null then
      v_subject_type := ${sqlString(subject.type)};
    end if;
  end if;`;
    })
    .join("\n");
}

export function telephonyFunctions(
  ctx: BlockSqlContext,
  n: TelephonyNames,
): string {
  const { fn, t, c, p } = n;

  const callMissing = fail("CALL_NOT_FOUND", "No call has this id", "P0002");

  const callJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'direction', ${row}.${c("direction")}, 'status', ${row}.${c("status")}, 'fromNumber', ${row}.${c("fromNumber")}, 'toNumber', ${row}.${c("toNumber")}, 'numberId', ${row}.${c("number")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'userId', ${row}.${c("userId")}, 'startedAt', ${row}.${c("startedAt")}, 'answeredAt', ${row}.${c("answeredAt")}, 'endedAt', ${row}.${c("endedAt")}, 'durationSeconds', ${row}.${c("durationSeconds")}, 'recordingPath', ${row}.${c("recordingPath")}, 'recordingConsent', ${row}.${c("recordingConsent")}, 'transcript', ${row}.${c("transcript")}, 'summary', ${row}.${c("summary")}, 'provider', ${row}.${c("provider")}, 'providerCallId', ${row}.${c("providerCallId")}, 'createdAt', ${row}.${c("createdAt")}, 'updatedAt', ${row}.${c("updatedAt")})`;

  const numberJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}, 'e164', ${row}.${p("e164")}, 'label', ${row}.${p("label")}, 'provider', ${row}.${p("provider")}, 'providerRef', ${row}.${p("providerRef")}, 'forwardTo', ${row}.${p("forwardTo")}, 'recordingMode', ${row}.${p("recordingMode")}, 'status', ${row}.${p("status")}, 'createdAt', ${row}.${p("createdAt")}, 'updatedAt', ${row}.${p("updatedAt")})`;

  const idKey = { expr: `x.${c("id")}`, dir: "desc", type: "uuid" } as const;

  const startedKeys = [
    { expr: `x.${c("startedAt")}`, dir: "desc", type: "timestamptz" },
    idKey,
  ] as const;

  const callPage = {
    name: "page_calls",
    from: t("calls"),
    alias: "x",
    where: [
      `x.${c("tenant")} = page_calls.tenant`,
      filterAny("callDirection", `x.${c("direction")}`),
      filterAny("status", `x.${c("status")}`),
      filterAny("subjectType", `x.${c("subjectType")}`),
      filterAny("subjectId", `x.${c("subjectId")}`),
      `(v_search is null or x.${c("fromNumber")} ilike v_search or x.${c("toNumber")} ilike v_search or x.${c("summary")} ilike v_search)`,
    ],
    keys: startedKeys,
    sorts: {
      startedAt: startedKeys,
      durationSeconds: [
        {
          expr: `coalesce(x.${c("durationSeconds")}, 0)`,
          dir: "desc",
          type: "integer",
        },
        idKey,
      ],
    },
    facets: { status: `x.${c("status")}`, direction: `x.${c("direction")}` },
    rowJson: callJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("CALL_INVALID", message, "22023"),
  } as const;

  const terminal =
    "('completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled')";

  return `
-- Creates or changes a phone number: number is { id?, e164, label?, provider,
-- providerRef?, forwardTo?, recordingMode? (off, consent, always), status?,
-- expectedVersion? (the updatedAt read; a changed number is STALE_WRITE) }.
-- Needs telephony.manage. A number belongs to one organization.
create or replace function ${fn("upsert_phone_number")}(tenant ${ctx.idType}, number jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old ${t("numbers")};
  v_row ${t("numbers")};
  v_id uuid;
begin
  if not ${ctx.scope.can("upsert_phone_number.tenant", n.manage)} then
    ${fail("CALL_FORBIDDEN", "You need telephony.manage to save a phone number")}
  end if;
  if jsonb_typeof(number) is distinct from 'object' then
    ${fail("CALL_INVALID", "number must be an object", "22023")}
  end if;
  v_id := nullif(number ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from ${t("numbers")} x
    where x.${p("id")} = v_id and x.${p("tenant")} = upsert_phone_number.tenant for update;
    if v_old.${p("id")} is null then
      ${fail("CALL_NUMBER_NOT_FOUND", "No phone number in this organization has this id", "P0002")}
    end if;
    -- expectedVersion is the updatedAt the caller read.
    if number ? 'expectedVersion' and v_old.${p("updatedAt")} is distinct from (number ->> 'expectedVersion')::timestamptz then
      ${fail(STALE_WRITE, "the phone number changed since it was read", STALE_WRITE_SQLSTATE)}
    end if;
  end if;
  if v_old.${p("id")} is null then
    insert into ${t("numbers")} (${p("tenant")}, ${p("e164")}, ${p("label")}, ${p("provider")}, ${p("providerRef")}, ${p("forwardTo")}, ${p("recordingMode")}, ${p("status")})
    values (upsert_phone_number.tenant, number ->> 'e164', nullif(trim(number ->> 'label'), ''), number ->> 'provider', nullif(number ->> 'providerRef', ''), nullif(number ->> 'forwardTo', ''),
      coalesce(number ->> 'recordingMode', 'off'), coalesce(number ->> 'status', 'active'))
    returning * into v_row;
    ${numberRecord(ctx, n, "phone_number.created", "v_row")}
  else
    update ${t("numbers")} x set
      ${p("e164")} = coalesce(number ->> 'e164', x.${p("e164")}),
      ${p("label")} = case when number ? 'label' then nullif(trim(number ->> 'label'), '') else x.${p("label")} end,
      ${p("provider")} = coalesce(number ->> 'provider', x.${p("provider")}),
      ${p("providerRef")} = case when number ? 'providerRef' then nullif(number ->> 'providerRef', '') else x.${p("providerRef")} end,
      ${p("forwardTo")} = case when number ? 'forwardTo' then nullif(number ->> 'forwardTo', '') else x.${p("forwardTo")} end,
      ${p("recordingMode")} = coalesce(number ->> 'recordingMode', x.${p("recordingMode")}),
      ${p("status")} = coalesce(number ->> 'status', x.${p("status")}),
      ${p("updatedAt")} = now()
    where x.${p("id")} = v_old.${p("id")}
    returning * into v_row;
    ${numberRecord(ctx, n, "phone_number.updated", "v_row")}
  end if;
  return ${numberJson("v_row")};
exception
  when unique_violation then
    ${fail("CALL_NUMBER_TAKEN", "This phone number is already registered", "23505")}
  when check_violation then
    ${fail("CALL_INVALID", "A phone number needs an E.164 number, a provider and a valid recording mode", "22023")}
end;
$$;
${userGrant(`${fn("upsert_phone_number")}(${ctx.idType}, jsonb)`)}

-- Removes a phone number. Its calls stay, without the number. Needs telephony.manage.
create or replace function ${fn("delete_phone_number")}(number uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("numbers")};
begin
  select * into v_row from ${t("numbers")} x where x.${p("id")} = delete_phone_number.number for update;
  if v_row.${p("id")} is null then
    return false;
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${p("tenant")}`,
    read: n.read,
    write: n.manage,
    missing: "return false;",
    forbidden: fail(
      "CALL_FORBIDDEN",
      "You need telephony.manage to remove a phone number",
    ),
    service: "false",
  })}
  delete from ${t("numbers")} x where x.${p("id")} = v_row.${p("id")};
  ${numberRecord(ctx, n, "phone_number.deleted", "v_row")}
  return true;
end;
$$;
${userGrant(`${fn("delete_phone_number")}(uuid)`)}

create or replace function ${fn("list_phone_numbers")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${ctx.scope.can("list_phone_numbers.tenant", n.read)} then
    ${fail("CALL_FORBIDDEN", "You need telephony.read to list phone numbers")}
  end if;
  return coalesce((
    select jsonb_agg(${numberJson("x")} order by x.${p("e164")})
    from ${t("numbers")} x where x.${p("tenant")} = list_phone_numbers.tenant
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_phone_numbers")}(${ctx.idType})`)}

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
create or replace function ${fn("call_upsert")}(tenant ${ctx.idType}, call jsonb, user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := call_upsert.tenant;
  v_old ${t("calls")};
  v_row ${t("calls")};
  v_direction text := call ->> 'direction';
  v_from text := regexp_replace(coalesce(call ->> 'from', ''), '[^0-9+]', '', 'g');
  v_to text := regexp_replace(coalesce(call ->> 'to', ''), '[^0-9+]', '', 'g');
  v_own text;
  v_other text;
  v_number ${t("numbers")};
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
    ${fail("CALL_INVALID", "call must be an object", "22023")}
  end if;
  if v_direction is null or v_direction not in ('in', 'out') then
    ${fail("CALL_INVALID", "direction must be in or out", "22023")}
  end if;
  if v_from = '' or v_to = '' then
    ${fail("CALL_INVALID", "A call needs from and to numbers", "22023")}
  end if;
  v_own := case when v_direction = 'in' then v_to else v_from end;
  v_other := case when v_direction = 'in' then v_from else v_to end;
  select * into v_number from ${t("numbers")} x
  where x.${p("e164")} = v_own and (v_tenant is null or x.${p("tenant")} = v_tenant);
  if v_tenant is null then
    v_tenant := v_number.${p("tenant")};
  end if;
  if v_tenant is null then
    ${fail("CALL_NUMBER_UNKNOWN", "No phone number of an organization matches the call's own number", "P0002")}
  end if;
  select * into v_old from ${t("calls")} x
  where x.${c("tenant")} = v_tenant and x.${c("provider")} = v_provider and x.${c("providerCallId")} = v_call_id for update;
  v_status := coalesce(nullif(call ->> 'status', ''), v_old.${c("status")}, 'completed');
  if v_status not in ('ringing', 'in_progress', 'completed', 'missed', 'busy', 'failed', 'voicemail', 'cancelled') then
    ${fail("CALL_INVALID", "status is not a call status", "22023")}
  end if;
  v_started := coalesce((call ->> 'startedAt')::timestamptz, v_old.${c("startedAt")}, now());
  v_answered := coalesce((call ->> 'answeredAt')::timestamptz, v_old.${c("answeredAt")});
  v_ended := coalesce((call ->> 'endedAt')::timestamptz, v_old.${c("endedAt")});
  v_duration := coalesce((call ->> 'durationSeconds')::integer, v_old.${c("durationSeconds")},
    case when v_answered is not null and v_ended is not null then greatest(0, extract(epoch from v_ended - v_answered)::integer) end);
  v_subject_type := coalesce(nullif(call ->> 'subjectType', ''), v_old.${c("subjectType")});
  v_subject_id := coalesce(nullif(call ->> 'subjectId', ''), v_old.${c("subjectId")});
  if (v_subject_type is null) <> (v_subject_id is null) then
    ${fail("CALL_INVALID", "subjectType and subjectId go together", "22023")}
  end if;
${partyLookup(n, ctx)}
  v_consent := coalesce((call ->> 'recordingConsent')::boolean, v_old.${c("recordingConsent")}, false);
  v_path := coalesce(nullif(call ->> 'recordingPath', ''), v_old.${c("recordingPath")});
  if v_path is not null and (
    coalesce(v_number.${p("recordingMode")}, 'off') = 'off'
    or (v_number.${p("recordingMode")} = 'consent' and not v_consent)
  ) then
    v_path := null;
  end if;
  if v_old.${c("id")} is null then
    insert into ${t("calls")} (${c("tenant")}, ${c("direction")}, ${c("status")}, ${c("fromNumber")}, ${c("toNumber")}, ${c("number")}, ${c("subjectType")}, ${c("subjectId")}, ${c("userId")},
      ${c("startedAt")}, ${c("answeredAt")}, ${c("endedAt")}, ${c("durationSeconds")}, ${c("recordingPath")}, ${c("recordingConsent")}, ${c("transcript")}, ${c("summary")}, ${c("provider")}, ${c("providerCallId")})
    values (v_tenant, v_direction, v_status, v_from, v_to, v_number.${p("id")}, v_subject_type, v_subject_id, call_upsert.user_id,
      v_started, v_answered, v_ended, v_duration, v_path, v_consent, call ->> 'transcript', call ->> 'summary', v_provider, v_call_id)
    returning * into v_row;
    ${callRecord(ctx, n, "call.started", "v_row", false)}
  else
    update ${t("calls")} x set
      ${c("status")} = v_status, ${c("number")} = coalesce(v_number.${p("id")}, x.${c("number")}),
      ${c("subjectType")} = v_subject_type, ${c("subjectId")} = v_subject_id,
      ${c("startedAt")} = v_started, ${c("answeredAt")} = v_answered, ${c("endedAt")} = v_ended, ${c("durationSeconds")} = v_duration,
      ${c("recordingPath")} = v_path, ${c("recordingConsent")} = v_consent,
      ${c("transcript")} = case when call ? 'transcript' then call ->> 'transcript' else x.${c("transcript")} end,
      ${c("summary")} = case when call ? 'summary' then call ->> 'summary' else x.${c("summary")} end,
      ${c("updatedAt")} = now()
    where x.${c("id")} = v_old.${c("id")}
    returning * into v_row;
    if v_old.${c("subjectId")} is null and v_row.${c("subjectId")} is not null then
      ${callRecord(ctx, n, "call.linked", "v_row", true)}
    end if;
  end if;
  if v_row.${c("status")} in ${terminal} and (v_old.${c("id")} is null or v_old.${c("status")} not in ${terminal}) then
    if v_row.${c("status")} = 'completed' then
      ${callRecord(ctx, n, "call.completed", "v_row", true)}
    elsif v_row.${c("status")} in ('missed', 'voicemail') then
      ${callRecord(ctx, n, "call.missed", "v_row", true)}
    end if;
  end if;
  return ${callJson("v_row")};
exception when check_violation then
  ${fail("CALL_INVALID", "The call has a value the call log refuses, such as a recording URL instead of a storage path", "22023")}
end;
$$;
revoke execute on function ${fn("call_upsert")}(${ctx.idType}, jsonb, uuid) from public, anon, authenticated;

-- Service role: writes a call from a provider's webhook, idempotent on
-- provider and providerCallId. tenant may be null: the organization that owns
-- the call's own number is used.
create or replace function ${fn("record_call")}(tenant ${ctx.idType}, call jsonb)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select ${fn("call_upsert")}(record_call.tenant, record_call.call, nullif(record_call.call ->> 'userId', '')::uuid)
$$;
${serviceGrant(`${fn("record_call")}(${ctx.idType}, jsonb)`)}

-- Logs a call by hand, or one the app placed through the provider: the caller
-- is the user. Needs telephony.write.
create or replace function ${fn("log_call")}(tenant ${ctx.idType}, call jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not ${ctx.scope.can("log_call.tenant", n.write)} then
    ${fail("CALL_FORBIDDEN", "You need telephony.write to log a call")}
  end if;
  if log_call.tenant is null then
    ${fail("CALL_INVALID", "tenant is required", "22023")}
  end if;
  return ${fn("call_upsert")}(log_call.tenant, log_call.call, auth.uid());
end;
$$;
${userGrant(`${fn("log_call")}(${ctx.idType}, jsonb)`)}

-- Changes what a person adds to a call: patch is { summary?, transcript?,
-- subjectType?, subjectId?, expectedVersion? }; both subject keys null unlink
-- it. Needs telephony.write.
create or replace function ${fn("update_call")}(call uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old ${t("calls")};
  v_row ${t("calls")};
begin
  select * into v_old from ${t("calls")} x where x.${c("id")} = update_call.call for update;
  if v_old.${c("id")} is null then
    ${callMissing}
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_old.${c("tenant")}`,
    read: n.read,
    write: n.write,
    missing: callMissing,
    forbidden: fail(
      "CALL_FORBIDDEN",
      "You need telephony.write to change a call",
    ),
    service: "false",
  })}
  -- expectedVersion is the updatedAt the caller read.
  if patch ? 'expectedVersion' and v_old.${c("updatedAt")} is distinct from (patch ->> 'expectedVersion')::timestamptz then
    ${fail(STALE_WRITE, "the call changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  update ${t("calls")} x set
    ${c("summary")} = case when patch ? 'summary' then nullif(patch ->> 'summary', '') else x.${c("summary")} end,
    ${c("transcript")} = case when patch ? 'transcript' then nullif(patch ->> 'transcript', '') else x.${c("transcript")} end,
    ${c("subjectType")} = case when patch ? 'subjectType' then nullif(patch ->> 'subjectType', '') else x.${c("subjectType")} end,
    ${c("subjectId")} = case when patch ? 'subjectId' then nullif(patch ->> 'subjectId', '') else x.${c("subjectId")} end,
    ${c("updatedAt")} = now()
  where x.${c("id")} = v_old.${c("id")}
  returning * into v_row;
  if v_row.${c("subjectId")} is not null and v_row.${c("subjectId")} is distinct from v_old.${c("subjectId")} then
    ${callRecord(ctx, n, "call.linked", "v_row", true)}
  end if;
  return ${callJson("v_row")};
exception when check_violation then
  ${fail("CALL_INVALID", "subjectType and subjectId go together", "22023")}
end;
$$;
${userGrant(`${fn("update_call")}(uuid, jsonb)`)}

create or replace function ${fn("get_call")}(call uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select ${callJson("x")} from ${t("calls")} x
  where x.${c("id")} = get_call.call and ${ctx.scope.can(`x.${c("tenant")}`, n.read)}
$$;
${userGrant(`${fn("get_call")}(uuid)`)}

-- The organization's calls as a keyset page, newest first. filters is {
-- callDirection (in or out), status, subjectType, subjectId (a value or a
-- list), search (a number or the summary), sort (startedAt, durationSeconds),
-- direction, facet, count, limit, after, paged, total, totalCap }. Needs
-- telephony.read.
create or replace function ${fn("page_calls")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_calls.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(callPage)}
begin
  if not ${ctx.scope.can("page_calls.tenant", n.read)} then
    ${fail("CALL_FORBIDDEN", "You need telephony.read to list calls")}
  end if;
  ${listBody(callPage)}
end;
$$;
${userGrant(`${fn("page_calls")}(${ctx.idType}, jsonb)`)}

-- The calls linked to a record, newest first, among those the caller can read.
create or replace function ${fn("calls_of")}(subject_type text, subject_id text, max_count integer default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${callJson("y")} order by y.${c("startedAt")} desc, y.${c("id")} desc), '[]'::jsonb)
  from (
    select x.* from ${t("calls")} x
    where x.${c("subjectType")} = calls_of.subject_type and x.${c("subjectId")} = calls_of.subject_id
      and ${ctx.scope.can(`x.${c("tenant")}`, n.read)}
    order by x.${c("startedAt")} desc, x.${c("id")} desc
    limit ${pageSize("calls_of.max_count", 50, 200)}
  ) y
$$;
${userGrant(`${fn("calls_of")}(text, text, integer)`)}
`;
}
