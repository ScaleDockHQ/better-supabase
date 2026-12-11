-- ==== alone: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:1a89d87cc84db6aa6bf64b0017d8fec5151019fef3fcf6c58da73a256bfe6773
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

create table "better_supabase"."contracts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000),
  -- The other party: a registered subject (a company or person of the parties block, say).
  "counterparty_type" text,
  "counterparty_id" text,
  "owner_id" uuid,
  "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated')),
  -- The contract value in minor units of currency.
  "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0),
  "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  "starts_on" date,
  "ends_on" date,
  "auto_renew" boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120),
  -- How many days before ends_on notice of termination is due.
  "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650),
  "renewed_count" integer not null default 0,
  "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null,
  "signed_at" timestamptz,
  "terminated_at" timestamptz,
  "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_contracts_check check (("counterparty_type" is null) = ("counterparty_id" is null)),
  constraint bsb_contracts_check1 check (("value" is null) = ("currency" is null)),
  constraint bsb_contracts_check2 check ("ends_on" is null or "starts_on" is null or "ends_on" >= "starts_on"),
  unique ("tenant_id", "id")
);
create index "contracts_status_idx" on "better_supabase"."contracts" ("tenant_id", "status", "ends_on");
create index "contracts_created_idx" on "better_supabase"."contracts" ("tenant_id", "created_at" desc, "id" desc);
create index "contracts_counterparty_idx" on "better_supabase"."contracts" ("tenant_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index "contracts_owner_idx" on "better_supabase"."contracts" ("tenant_id", "owner_id") where "owner_id" is not null;
create index "contracts_signature_idx" on "better_supabase"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "better_supabase"."contracts" enable row level security;
revoke all on "better_supabase"."contracts" from public, anon, authenticated;
grant select on "better_supabase"."contracts" to authenticated;
grant all on "better_supabase"."contracts" to service_role;
create policy bsb_contracts_read on "better_supabase"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

create table "better_supabase"."contract_obligations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "contract_id" uuid not null,
  "title" text not null constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000),
  "due_on" date,
  "owner_id" uuid,
  "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived')),
  "completed_at" timestamptz,
  "completed_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "contract_id") references "better_supabase"."contracts" ("tenant_id", "id") on delete cascade
);
create index "contract_obligations_parent_idx" on "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "due_on");
create index "contract_obligations_owner_idx" on "better_supabase"."contract_obligations" ("tenant_id", "owner_id", "due_on") where "owner_id" is not null;
create index "contract_obligations_due_idx" on "better_supabase"."contract_obligations" ("tenant_id", "due_on") where "status" = 'open';
alter table "better_supabase"."contract_obligations" enable row level security;
revoke all on "better_supabase"."contract_obligations" from public, anon, authenticated;
grant select on "better_supabase"."contract_obligations" to authenticated;
grant all on "better_supabase"."contract_obligations" to service_role;
create policy bsb_contract_obligations_read on "better_supabase"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "better_supabase"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."tenant_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("tenant_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."tenant_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "better_supabase"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "better_supabase"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "better_supabase"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."tenant_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "better_supabase"."contracts" ("tenant_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."tenant_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "better_supabase"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "better_supabase"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status" = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "better_supabase"."get_contract"(v_row."id");
    end if;
  end if;
  return "better_supabase"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "better_supabase"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "better_supabase"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "better_supabase"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "better_supabase"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "better_supabase"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "better_supabase"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "better_supabase"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "better_supabase"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "better_supabase"."contract_signature_settled"();

create or replace function "better_supabase"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_contract"(uuid) from public, anon;
grant execute on function "better_supabase"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."contracts" y
    where (list_contracts.tenant is null or y."tenant_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status" = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "better_supabase"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "better_supabase"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "better_supabase"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "better_supabase"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "better_supabase"."contract_schedule_renewal"(v_row."id");
      null;
      v_renewed := v_renewed + 1;
    else
      perform "better_supabase"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "better_supabase"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "better_supabase"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "better_supabase"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "better_supabase"."contracts"%rowtype;
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "better_supabase"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_contract."tenant_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."tenant_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "better_supabase"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "better_supabase"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "better_supabase"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "better_supabase"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."contract_obligations" y
    where y."tenant_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."contracts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contracts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contracts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contracts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."contract_obligations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contract_obligations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contract_obligations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contract_obligations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:62e1c6f4ff5beba30c8ce8c2b12e08ace251abac144709bd8d64d8203984b261
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

create table "better_supabase"."contracts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000),
  -- The other party: a registered subject (a company or person of the parties block, say).
  "counterparty_type" text,
  "counterparty_id" text,
  "owner_id" uuid,
  "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated')),
  -- The contract value in minor units of currency.
  "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0),
  "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  "starts_on" date,
  "ends_on" date,
  "auto_renew" boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120),
  -- How many days before ends_on notice of termination is due.
  "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650),
  "renewed_count" integer not null default 0,
  "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null,
  "signed_at" timestamptz,
  "terminated_at" timestamptz,
  "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_contracts_check check (("counterparty_type" is null) = ("counterparty_id" is null)),
  constraint bsb_contracts_check1 check (("value" is null) = ("currency" is null)),
  constraint bsb_contracts_check2 check ("ends_on" is null or "starts_on" is null or "ends_on" >= "starts_on"),
  unique ("tenant_id", "id")
);
create index "contracts_status_idx" on "better_supabase"."contracts" ("tenant_id", "status", "ends_on");
create index "contracts_created_idx" on "better_supabase"."contracts" ("tenant_id", "created_at" desc, "id" desc);
create index "contracts_counterparty_idx" on "better_supabase"."contracts" ("tenant_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index "contracts_owner_idx" on "better_supabase"."contracts" ("tenant_id", "owner_id") where "owner_id" is not null;
create index "contracts_signature_idx" on "better_supabase"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "better_supabase"."contracts" enable row level security;
revoke all on "better_supabase"."contracts" from public, anon, authenticated;
grant select on "better_supabase"."contracts" to authenticated;
grant all on "better_supabase"."contracts" to service_role;
create policy bsb_contracts_read on "better_supabase"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

create table "better_supabase"."contract_obligations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "contract_id" uuid not null,
  "title" text not null constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000),
  "due_on" date,
  "owner_id" uuid,
  "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived')),
  "completed_at" timestamptz,
  "completed_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "contract_id") references "better_supabase"."contracts" ("tenant_id", "id") on delete cascade
);
create index "contract_obligations_parent_idx" on "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "due_on");
create index "contract_obligations_owner_idx" on "better_supabase"."contract_obligations" ("tenant_id", "owner_id", "due_on") where "owner_id" is not null;
create index "contract_obligations_due_idx" on "better_supabase"."contract_obligations" ("tenant_id", "due_on") where "status" = 'open';
alter table "better_supabase"."contract_obligations" enable row level security;
revoke all on "better_supabase"."contract_obligations" from public, anon, authenticated;
grant select on "better_supabase"."contract_obligations" to authenticated;
grant all on "better_supabase"."contract_obligations" to service_role;
create policy bsb_contract_obligations_read on "better_supabase"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "better_supabase"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."tenant_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("tenant_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."tenant_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "better_supabase"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "better_supabase"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  perform "better_supabase".emit_event('contract.status_changed', jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'status', v_row."status", 'previousStatus', v_from), 'contracts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract.status_changed',
    category => 'data',
    target_type => 'contract',
    record_id => v_row."id"::text,
    summary => 'moved contract ' || v_row."title" || ' from ' || v_from || ' to ' || v_row."status",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'status', v_row."status", 'previousStatus', v_from)
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "better_supabase"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."tenant_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "better_supabase"."contracts" ("tenant_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."tenant_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('contract.created', jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'title', v_row."title", 'status', v_row."status"), 'contracts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract.created',
    category => 'data',
    target_type => 'contract',
    record_id => v_row."id"::text,
    summary => 'created contract' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'title', v_row."title", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "better_supabase"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  perform "better_supabase".emit_event('contract.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'title', v_row."title", 'status', v_row."status"), 'contracts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract.updated',
    category => 'data',
    target_type => 'contract',
    record_id => v_row."id"::text,
    summary => 'updated contract' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'title', v_row."title", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "better_supabase"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status" = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "better_supabase"."get_contract"(v_row."id");
    end if;
  end if;
  return "better_supabase"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "better_supabase"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "better_supabase"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "better_supabase"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "better_supabase"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "better_supabase"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "better_supabase"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "better_supabase"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "better_supabase"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "better_supabase"."contract_signature_settled"();

create or replace function "better_supabase"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_contract"(uuid) from public, anon;
grant execute on function "better_supabase"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."contracts" y
    where (list_contracts.tenant is null or y."tenant_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status" = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "better_supabase"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "better_supabase"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "better_supabase"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "better_supabase"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "better_supabase"."contract_schedule_renewal"(v_row."id");
      perform "better_supabase".emit_event('contract.renewed', jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'endsOn', v_row."ends_on", 'renewedCount', v_row."renewed_count"), 'contracts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract.renewed',
    category => 'data',
    target_type => 'contract',
    record_id => v_row."id"::text,
    summary => 'renewed contract ' || v_row."title" || ' to ' || v_row."ends_on"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'endsOn', v_row."ends_on", 'renewedCount', v_row."renewed_count")
  );
      v_renewed := v_renewed + 1;
    else
      perform "better_supabase"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "better_supabase"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "better_supabase"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "better_supabase"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "better_supabase"."contracts"%rowtype;
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "better_supabase"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_contract."tenant_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."tenant_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "better_supabase"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    perform "better_supabase".emit_event('contract_obligation.created', jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status"), 'obligations/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract_obligation.created',
    category => 'data',
    target_type => 'obligation',
    record_id => v_row."id"::text,
    summary => 'created obligation' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status")
  );
  else
    perform "better_supabase".emit_event('contract_obligation.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status"), 'obligations/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract_obligation.updated',
    category => 'data',
    target_type => 'obligation',
    record_id => v_row."id"::text,
    summary => 'updated obligation' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "better_supabase"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('contract_obligation.status_changed', jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status"), 'obligations/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract_obligation.status_changed',
    category => 'data',
    target_type => 'obligation',
    record_id => v_row."id"::text,
    summary => 'marked obligation' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "better_supabase"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "better_supabase"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."contract_obligations" y
    where y."tenant_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."contracts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contracts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contracts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contracts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."contract_obligations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contract_obligations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contract_obligations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contract_obligations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.contracts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"contract","event_prefix":"contract"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.contract_obligations deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"contract_obligation","event_prefix":"contract_obligation"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:4bba102291af34725672f0d91a6002200cb2407d32dadd9f8d5c442bd7512ae5
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

create table "app_private"."contracts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000),
  -- The other party: a registered subject (a company or person of the parties block, say).
  "counterparty_type" text,
  "counterparty_id" text,
  "owner_id" uuid,
  "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated')),
  -- The contract value in minor units of currency.
  "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0),
  "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  "starts_on" date,
  "ends_on" date,
  "auto_renew" boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120),
  -- How many days before ends_on notice of termination is due.
  "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650),
  "renewed_count" integer not null default 0,
  "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null,
  "signed_at" timestamptz,
  "terminated_at" timestamptz,
  "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_contracts_check check (("counterparty_type" is null) = ("counterparty_id" is null)),
  constraint bsb_contracts_check1 check (("value" is null) = ("currency" is null)),
  constraint bsb_contracts_check2 check ("ends_on" is null or "starts_on" is null or "ends_on" >= "starts_on"),
  unique ("tenant_id", "id")
);
create index "contracts_status_idx" on "app_private"."contracts" ("tenant_id", "status", "ends_on");
create index "contracts_created_idx" on "app_private"."contracts" ("tenant_id", "created_at" desc, "id" desc);
create index "contracts_counterparty_idx" on "app_private"."contracts" ("tenant_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index "contracts_owner_idx" on "app_private"."contracts" ("tenant_id", "owner_id") where "owner_id" is not null;
create index "contracts_signature_idx" on "app_private"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "app_private"."contracts" enable row level security;
revoke all on "app_private"."contracts" from public, anon, authenticated;
grant select on "app_private"."contracts" to authenticated;
grant all on "app_private"."contracts" to service_role;
create policy bsb_contracts_read on "app_private"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

create table "app_private"."contract_obligations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "contract_id" uuid not null,
  "title" text not null constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000),
  "due_on" date,
  "owner_id" uuid,
  "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived')),
  "completed_at" timestamptz,
  "completed_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "contract_id") references "app_private"."contracts" ("tenant_id", "id") on delete cascade
);
create index "contract_obligations_parent_idx" on "app_private"."contract_obligations" ("tenant_id", "contract_id", "due_on");
create index "contract_obligations_owner_idx" on "app_private"."contract_obligations" ("tenant_id", "owner_id", "due_on") where "owner_id" is not null;
create index "contract_obligations_due_idx" on "app_private"."contract_obligations" ("tenant_id", "due_on") where "status" = 'open';
alter table "app_private"."contract_obligations" enable row level security;
revoke all on "app_private"."contract_obligations" from public, anon, authenticated;
grant select on "app_private"."contract_obligations" to authenticated;
grant all on "app_private"."contract_obligations" to service_role;
create policy bsb_contract_obligations_read on "app_private"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "app_private"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
begin
  select * into v_row from "app_private"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."tenant_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("tenant_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."tenant_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "app_private"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "app_private"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "app_private"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "app_private"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "app_private"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "app_private"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "app_private"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."tenant_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "app_private"."contracts" ("tenant_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."tenant_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "app_private"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "app_private"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "app_private"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "app_private"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "app_private"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status" = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "app_private"."get_contract"(v_row."id");
    end if;
  end if;
  return "app_private"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "app_private"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "app_private"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "app_private"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "app_private"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "app_private"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "app_private"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "app_private"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "app_private"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "app_private"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "app_private"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "app_private"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "app_private"."contract_signature_settled"();

create or replace function "app_private"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."contracts"%rowtype;
begin
  select * into v_row from "app_private"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_contract"(uuid) from public, anon;
grant execute on function "app_private"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "app_private"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "app_private"."contracts" y
    where (list_contracts.tenant is null or y."tenant_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status" = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "app_private"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "app_private"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "app_private"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "app_private"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "app_private"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "app_private"."contract_schedule_renewal"(v_row."id");
      null;
      v_renewed := v_renewed + 1;
    else
      perform "app_private"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "app_private"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "app_private"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "app_private"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "app_private"."contracts"%rowtype;
  v_row "app_private"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "app_private"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_contract."tenant_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "app_private"."contract_obligations" ("tenant_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."tenant_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "app_private"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "app_private"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "app_private"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "app_private"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "app_private"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "app_private"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "app_private"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "app_private"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "app_private"."contract_obligations" y
    where y."tenant_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "app_private"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "app_private"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "app_private"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."contracts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."contracts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."contracts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."contracts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."contract_obligations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."contract_obligations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."contract_obligations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."contract_obligations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:1361714fc81ca22df382ba1556581474d12f5f5fa564cc1186a76eae1316cafb
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

create table "better_supabase"."contracts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000),
  -- The other party: a registered subject (a company or person of the parties block, say).
  "counterparty_type" text,
  "counterparty_id" text,
  "owner_id" uuid,
  "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated')),
  -- The contract value in minor units of currency.
  "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0),
  "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  "starts_on" date,
  "ends_on" date,
  "auto_renew" boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120),
  -- How many days before ends_on notice of termination is due.
  "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650),
  "renewed_count" integer not null default 0,
  "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null,
  "signed_at" timestamptz,
  "terminated_at" timestamptz,
  "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_contracts_check check (("counterparty_type" is null) = ("counterparty_id" is null)),
  constraint bsb_contracts_check1 check (("value" is null) = ("currency" is null)),
  constraint bsb_contracts_check2 check ("ends_on" is null or "starts_on" is null or "ends_on" >= "starts_on"),
  unique ("tenant_id", "id")
);
create index "contracts_status_idx" on "better_supabase"."contracts" ("tenant_id", "status", "ends_on");
create index "contracts_created_idx" on "better_supabase"."contracts" ("tenant_id", "created_at" desc, "id" desc);
create index "contracts_counterparty_idx" on "better_supabase"."contracts" ("tenant_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index "contracts_owner_idx" on "better_supabase"."contracts" ("tenant_id", "owner_id") where "owner_id" is not null;
create index "contracts_signature_idx" on "better_supabase"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "better_supabase"."contracts" enable row level security;
revoke all on "better_supabase"."contracts" from public, anon, authenticated;
grant select on "better_supabase"."contracts" to authenticated;
grant all on "better_supabase"."contracts" to service_role;
create policy bsb_contracts_read on "better_supabase"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

create table "better_supabase"."contract_obligations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "contract_id" uuid not null,
  "title" text not null constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000),
  "due_on" date,
  "owner_id" uuid,
  "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived')),
  "completed_at" timestamptz,
  "completed_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "contract_id") references "better_supabase"."contracts" ("tenant_id", "id") on delete cascade
);
create index "contract_obligations_parent_idx" on "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "due_on");
create index "contract_obligations_owner_idx" on "better_supabase"."contract_obligations" ("tenant_id", "owner_id", "due_on") where "owner_id" is not null;
create index "contract_obligations_due_idx" on "better_supabase"."contract_obligations" ("tenant_id", "due_on") where "status" = 'open';
alter table "better_supabase"."contract_obligations" enable row level security;
revoke all on "better_supabase"."contract_obligations" from public, anon, authenticated;
grant select on "better_supabase"."contract_obligations" to authenticated;
grant all on "better_supabase"."contract_obligations" to service_role;
create policy bsb_contract_obligations_read on "better_supabase"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "better_supabase"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."tenant_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("tenant_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."tenant_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "better_supabase"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "better_supabase"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "better_supabase"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."tenant_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "better_supabase"."contracts" ("tenant_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."tenant_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "better_supabase"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "better_supabase"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status" = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "better_supabase"."get_contract"(v_row."id");
    end if;
  end if;
  return "better_supabase"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "better_supabase"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "better_supabase"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "better_supabase"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "better_supabase"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "better_supabase"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "better_supabase"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "better_supabase"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "better_supabase"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "better_supabase"."contract_signature_settled"();

create or replace function "better_supabase"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_contract"(uuid) from public, anon;
grant execute on function "better_supabase"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."contracts" y
    where (list_contracts.tenant is null or y."tenant_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status" = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "better_supabase"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "better_supabase"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "better_supabase"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "better_supabase"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "better_supabase"."contract_schedule_renewal"(v_row."id");
      null;
      v_renewed := v_renewed + 1;
    else
      perform "better_supabase"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "better_supabase"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "better_supabase"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "better_supabase"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "better_supabase"."contracts"%rowtype;
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "better_supabase"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_contract."tenant_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."tenant_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "better_supabase"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "better_supabase"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "better_supabase"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "better_supabase"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."contract_obligations" y
    where y."tenant_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."contracts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contracts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contracts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contracts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."contract_obligations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contract_obligations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contract_obligations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contract_obligations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.contracts.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_contract"($1, $2) $$;
revoke execute on function "api"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "api"."create_contract"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_contract"($1, $2) $$;
revoke execute on function "api"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_contract"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."transition_contract"($1, $2, $3) $$;
revoke execute on function "api"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "api"."transition_contract"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."send_contract_for_signature"($1, $2, $3, $4) $$;
revoke execute on function "api"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "api"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

create or replace function "api"."get_contract"(contract_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_contract"($1) $$;
revoke execute on function "api"."get_contract"(uuid) from public, anon;
grant execute on function "api"."get_contract"(uuid) to authenticated, service_role;

create or replace function "api"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_contracts"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_contracts"($1, $2) $$;
revoke execute on function "api"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_contracts"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."run_contract_renewals"(as_of date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_contract_renewals"($1) $$;
revoke execute on function "api"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "api"."run_contract_renewals"(date) to service_role;

create or replace function "api"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_contract_obligation"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "api"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_contract_obligation_status"($1, $2) $$;
revoke execute on function "api"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "api"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "api"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_contract_obligation"($1) $$;
revoke execute on function "api"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "api"."delete_contract_obligation"(uuid) to authenticated, service_role;

create or replace function "api"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_contract_obligations"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "api"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

create or replace function "api"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_contract_obligations"($1, $2) $$;
revoke execute on function "api"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:694517cc5b4933fe1e74da73985fc3cf519b7c41f34a3a8805df688cff372e23
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

-- better_supabase.contracts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."contracts" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."contracts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."contracts" add column if not exists "title" text constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."contracts" add column if not exists "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000);
alter table "better_supabase"."contracts" add column if not exists "counterparty_type" text;
alter table "better_supabase"."contracts" add column if not exists "counterparty_id" text;
alter table "better_supabase"."contracts" add column if not exists "owner_id" uuid;
alter table "better_supabase"."contracts" add column if not exists "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated'));
alter table "better_supabase"."contracts" add column if not exists "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0);
alter table "better_supabase"."contracts" add column if not exists "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."contracts" add column if not exists "starts_on" date;
alter table "better_supabase"."contracts" add column if not exists "ends_on" date;
alter table "better_supabase"."contracts" add column if not exists "auto_renew" boolean not null default false;
alter table "better_supabase"."contracts" add column if not exists "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120);
alter table "better_supabase"."contracts" add column if not exists "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650);
alter table "better_supabase"."contracts" add column if not exists "renewed_count" integer not null default 0;
alter table "better_supabase"."contracts" add column if not exists "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null;
alter table "better_supabase"."contracts" add column if not exists "signed_at" timestamptz;
alter table "better_supabase"."contracts" add column if not exists "terminated_at" timestamptz;
alter table "better_supabase"."contracts" add column if not exists "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000);
alter table "better_supabase"."contracts" add column if not exists "created_by" uuid;
alter table "better_supabase"."contracts" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."contracts" add column if not exists "updated_at" timestamptz not null default now();
create unique index if not exists "bsb_contracts_tenant_id_key" on "better_supabase"."contracts" ("tenant_id", "id");
create index if not exists "contracts_status_idx" on "better_supabase"."contracts" ("tenant_id", "status", "ends_on");
create index if not exists "contracts_created_idx" on "better_supabase"."contracts" ("tenant_id", "created_at" desc, "id" desc);
create index if not exists "contracts_counterparty_idx" on "better_supabase"."contracts" ("tenant_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index if not exists "contracts_owner_idx" on "better_supabase"."contracts" ("tenant_id", "owner_id") where "owner_id" is not null;
create index if not exists "contracts_signature_idx" on "better_supabase"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "better_supabase"."contracts" enable row level security;
grant select on "better_supabase"."contracts" to authenticated;
grant all on "better_supabase"."contracts" to service_role;
create policy bsb_contracts_select on "better_supabase"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- better_supabase.contract_obligations is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."contract_obligations" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."contract_obligations" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."contract_obligations" add column if not exists "contract_id" uuid;
alter table "better_supabase"."contract_obligations" add column if not exists "title" text constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."contract_obligations" add column if not exists "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000);
alter table "better_supabase"."contract_obligations" add column if not exists "due_on" date;
alter table "better_supabase"."contract_obligations" add column if not exists "owner_id" uuid;
alter table "better_supabase"."contract_obligations" add column if not exists "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived'));
alter table "better_supabase"."contract_obligations" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."contract_obligations" add column if not exists "completed_by" uuid;
alter table "better_supabase"."contract_obligations" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."contract_obligations" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "contract_obligations_parent_idx" on "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "due_on");
create index if not exists "contract_obligations_owner_idx" on "better_supabase"."contract_obligations" ("tenant_id", "owner_id", "due_on") where "owner_id" is not null;
create index if not exists "contract_obligations_due_idx" on "better_supabase"."contract_obligations" ("tenant_id", "due_on") where "status" = 'open';
alter table "better_supabase"."contract_obligations" enable row level security;
grant select on "better_supabase"."contract_obligations" to authenticated;
grant all on "better_supabase"."contract_obligations" to service_role;
create policy bsb_contract_obligations_select on "better_supabase"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "better_supabase"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."tenant_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("tenant_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."tenant_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "better_supabase"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "better_supabase"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status"::text;
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = better_supabase.as_column_type(contract_apply_status.status, (null::"better_supabase"."contracts")."status"),
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "better_supabase"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."tenant_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "better_supabase"."contracts" ("tenant_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."tenant_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "better_supabase"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_row."tenant_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."tenant_id" = v_row."tenant_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "better_supabase"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status"::text = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "better_supabase"."get_contract"(v_row."id");
    end if;
  end if;
  return "better_supabase"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "better_supabase"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "better_supabase"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."tenant_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "better_supabase"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "better_supabase"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "better_supabase"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "better_supabase"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "better_supabase"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "better_supabase"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "better_supabase"."contract_signature_settled"();

create or replace function "better_supabase"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_contract"(uuid) from public, anon;
grant execute on function "better_supabase"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."contracts" y
    where (list_contracts.tenant is null or y."tenant_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status"::text = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contracts" x
      where x."tenant_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "better_supabase"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "better_supabase"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "better_supabase"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "better_supabase"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "better_supabase"."contract_schedule_renewal"(v_row."id");
      null;
      v_renewed := v_renewed + 1;
    else
      perform "better_supabase"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "better_supabase"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "better_supabase"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "better_supabase"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "better_supabase"."contracts"%rowtype;
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "better_supabase"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."organization_id" = v_contract."tenant_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "better_supabase"."contract_obligations" ("tenant_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."tenant_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "better_supabase"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "better_supabase"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contract_obligations" x set "status" = better_supabase.as_column_type(set_contract_obligation_status.status, (null::"better_supabase"."contract_obligations")."status"),
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "better_supabase"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "better_supabase"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."contract_obligations" y
    where y."tenant_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contract_obligations" x
      where x."tenant_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."contracts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contracts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contracts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contracts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."contract_obligations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contract_obligations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contract_obligations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contract_obligations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block contracts@1 managed
-- @bsb-hash sha256:31eb67739d12e87a5204270640bdd8920e6ea512c84360fe9bf74b5ed1b9e635
-- Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.

create table "better_supabase"."contracts" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "title" text not null constraint bsb_contracts_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contracts_description_check check ("description" is null or length("description") <= 10000),
  -- The other party: a registered subject (a company or person of the parties block, say).
  "counterparty_type" text,
  "counterparty_id" text,
  "owner_id" uuid,
  "status" text not null default 'draft' constraint bsb_contracts_status_check check ("status" in ('draft', 'in_review', 'out_for_signature', 'active', 'expired', 'terminated')),
  -- The contract value in minor units of currency.
  "value" bigint constraint bsb_contracts_value_check check ("value" is null or "value" >= 0),
  "currency" text constraint bsb_contracts_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  "starts_on" date,
  "ends_on" date,
  "auto_renew" boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  "renewal_months" integer not null default 12 constraint bsb_contracts_renewal_months_check check ("renewal_months" >= 1 and "renewal_months" <= 120),
  -- How many days before ends_on notice of termination is due.
  "notice_days" integer not null default 30 constraint bsb_contracts_notice_days_check check ("notice_days" >= 0 and "notice_days" <= 3650),
  "renewed_count" integer not null default 0,
  "signature_request_id" uuid references "better_supabase"."signature_requests" ("id") on delete set null,
  "signed_at" timestamptz,
  "terminated_at" timestamptz,
  "termination_reason" text constraint bsb_contracts_termination_reason_check check ("termination_reason" is null or length("termination_reason") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_contracts_check check (("counterparty_type" is null) = ("counterparty_id" is null)),
  constraint bsb_contracts_check1 check (("value" is null) = ("currency" is null)),
  constraint bsb_contracts_check2 check ("ends_on" is null or "starts_on" is null or "ends_on" >= "starts_on"),
  unique ("org_id", "id")
);
create index "contracts_status_idx" on "better_supabase"."contracts" ("org_id", "status", "ends_on");
create index "contracts_created_idx" on "better_supabase"."contracts" ("org_id", "created_at" desc, "id" desc);
create index "contracts_counterparty_idx" on "better_supabase"."contracts" ("org_id", "counterparty_type", "counterparty_id") where "counterparty_type" is not null;
create index "contracts_owner_idx" on "better_supabase"."contracts" ("org_id", "owner_id") where "owner_id" is not null;
create index "contracts_signature_idx" on "better_supabase"."contracts" ("signature_request_id") where "signature_request_id" is not null;
alter table "better_supabase"."contracts" enable row level security;
revoke all on "better_supabase"."contracts" from public, anon, authenticated;
grant select on "better_supabase"."contracts" to authenticated;
grant all on "better_supabase"."contracts" to service_role;
create policy bsb_contracts_read on "better_supabase"."contracts"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

create table "better_supabase"."contract_obligations" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "contract_id" uuid not null,
  "title" text not null constraint bsb_contract_obligations_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_contract_obligations_description_check check ("description" is null or length("description") <= 4000),
  "due_on" date,
  "owner_id" uuid,
  "status" text not null default 'open' constraint bsb_contract_obligations_status_check check ("status" in ('open', 'done', 'waived')),
  "completed_at" timestamptz,
  "completed_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("org_id", "contract_id") references "better_supabase"."contracts" ("org_id", "id") on delete cascade
);
create index "contract_obligations_parent_idx" on "better_supabase"."contract_obligations" ("org_id", "contract_id", "due_on");
create index "contract_obligations_owner_idx" on "better_supabase"."contract_obligations" ("org_id", "owner_id", "due_on") where "owner_id" is not null;
create index "contract_obligations_due_idx" on "better_supabase"."contract_obligations" ("org_id", "due_on") where "status" = 'open';
alter table "better_supabase"."contract_obligations" enable row level security;
revoke all on "better_supabase"."contract_obligations" from public, anon, authenticated;
grant select on "better_supabase"."contract_obligations" to authenticated;
grant all on "better_supabase"."contract_obligations" to service_role;
create policy bsb_contract_obligations_read on "better_supabase"."contract_obligations"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))));

-- Keeps the contract's renewal reminder in step with its terms: while it is
-- active with an end date, the reminders block holds one occurrence at the
-- notice deadline and the owner a reminder before it (options.reminderDays).
create or replace function "better_supabase"."contract_schedule_renewal"(contract_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_schedule_renewal.contract_id;
  if not found then
    return;
  end if;
  if v_row."status" <> 'active' or v_row."ends_on" is null then
    delete from "better_supabase"."reminders" x where x."org_id" = v_row."org_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    delete from "better_supabase"."recurrence_rules" x where x."org_id" = v_row."org_id" and x."subject_type" = 'contract' and x."subject_id" = v_row."id"::text;
    return;
  end if;
  insert into "better_supabase"."recurrence_rules" ("org_id", "subject_type", "subject_id", "dtstart", "tzid")
  values (v_row."org_id", 'contract', v_row."id"::text, ((case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end)::timestamp + interval '9 hours') at time zone 'UTC', 'UTC')
  on conflict ("org_id", "subject_type", "subject_id") do update
    set "dtstart" = excluded."dtstart", "tzid" = excluded."tzid";
  if v_row."owner_id" is not null and not exists (
    select 1 from "better_supabase"."reminders" x
    where x."org_id" = v_row."org_id" and x."subject_type" = 'contract'
      and x."subject_id" = v_row."id"::text and x."user_id" = v_row."owner_id"
  ) then
    insert into "better_supabase"."reminders" ("org_id", "subject_type", "subject_id", "user_id", "offset_minutes")
    values (v_row."org_id", 'contract', v_row."id"::text, v_row."owner_id", 20160);
  end if;
end;
$$;
revoke execute on function "better_supabase"."contract_schedule_renewal"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_schedule_renewal"(uuid) to service_role;

-- Moves a contract to a status, stamps the timestamps the status carries and
-- records contract.status_changed. Callers check permissions and transitions.
create or replace function "better_supabase"."contract_apply_status"(contract_id uuid, status text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."contract_apply_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."contract_apply_status"(uuid, text, text) to service_role;

-- Creates a draft contract. attrs: title (required), description,
-- counterpartyType and counterpartyId (a registered subject), ownerId, value
-- (minor units as text) and currency, startsOn, endsOn, autoRenew,
-- renewalMonths and noticeDays. fields: the extra columns to set.

create or replace function "better_supabase"."create_contract"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_contract.tenant, 'contracts.write'), false)) then
    raise exception 'not allowed to create contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_row."org_id" := create_contract.tenant;
  v_row."auto_renew" := false;
  v_row."renewal_months" := 12;
  v_row."notice_days" := 30;
  v_row."owner_id" := auth.uid();
  v_row."title" := case when create_contract.attrs ? 'title' then (create_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when create_contract.attrs ? 'description' then (create_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when create_contract.attrs ? 'counterpartyType' then (create_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when create_contract.attrs ? 'counterpartyId' then (create_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when create_contract.attrs ? 'ownerId' then (create_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when create_contract.attrs ? 'value' then (create_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when create_contract.attrs ? 'currency' then (create_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when create_contract.attrs ? 'startsOn' then (create_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when create_contract.attrs ? 'endsOn' then (create_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when create_contract.attrs ? 'autoRenew' then (create_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when create_contract.attrs ? 'renewalMonths' then (create_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when create_contract.attrs ? 'noticeDays' then (create_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."org_id" = v_row."org_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  insert into "better_supabase"."contracts" ("org_id", "title", "description", "counterparty_type", "counterparty_id", "owner_id", "value", "currency", "starts_on", "ends_on", "auto_renew", "renewal_months", "notice_days", "created_by")
  values (v_row."org_id", v_row."title", v_row."description", v_row."counterparty_type", v_row."counterparty_id", v_row."owner_id", v_row."value", upper(v_row."currency"), v_row."starts_on", v_row."ends_on", coalesce(v_row."auto_renew", false), coalesce(v_row."renewal_months", 12), coalesce(v_row."notice_days", 30), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_contract"(uuid, jsonb) to authenticated, service_role;

-- Changes a contract's terms while it is a draft or in review. An active
-- contract takes changes to its owner, description and renewal terms only,
-- and its renewal reminder moves with them.

create or replace function "better_supabase"."update_contract"(contract_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = update_contract.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contracts' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_contract.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."status" not in ('draft', 'in_review', 'active') then
    raise exception 'this contract can no longer change' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  if v_row."status" = 'active' and exists (
    select 1 from jsonb_object_keys(update_contract.attrs) k
    where k not in ('description', 'ownerId', 'autoRenew', 'renewalMonths', 'noticeDays')
  ) then
    raise exception 'an active contract changes only its owner, description and renewal terms' using errcode = '55000', hint = 'CONTRACT_LOCKED';
  end if;
  v_owner := v_row."owner_id";
  v_row."title" := case when update_contract.attrs ? 'title' then (update_contract.attrs ->> 'title')::text else v_row."title" end;
  v_row."description" := case when update_contract.attrs ? 'description' then (update_contract.attrs ->> 'description')::text else v_row."description" end;
  v_row."counterparty_type" := case when update_contract.attrs ? 'counterpartyType' then (update_contract.attrs ->> 'counterpartyType')::text else v_row."counterparty_type" end;
  v_row."counterparty_id" := case when update_contract.attrs ? 'counterpartyId' then (update_contract.attrs ->> 'counterpartyId')::text else v_row."counterparty_id" end;
  v_row."owner_id" := case when update_contract.attrs ? 'ownerId' then (update_contract.attrs ->> 'ownerId')::uuid else v_row."owner_id" end;
  v_row."value" := case when update_contract.attrs ? 'value' then (update_contract.attrs ->> 'value')::bigint else v_row."value" end;
  v_row."currency" := case when update_contract.attrs ? 'currency' then (update_contract.attrs ->> 'currency')::text else v_row."currency" end;
  v_row."starts_on" := case when update_contract.attrs ? 'startsOn' then (update_contract.attrs ->> 'startsOn')::date else v_row."starts_on" end;
  v_row."ends_on" := case when update_contract.attrs ? 'endsOn' then (update_contract.attrs ->> 'endsOn')::date else v_row."ends_on" end;
  v_row."auto_renew" := case when update_contract.attrs ? 'autoRenew' then (update_contract.attrs ->> 'autoRenew')::boolean else v_row."auto_renew" end;
  v_row."renewal_months" := case when update_contract.attrs ? 'renewalMonths' then (update_contract.attrs ->> 'renewalMonths')::integer else v_row."renewal_months" end;
  v_row."notice_days" := case when update_contract.attrs ? 'noticeDays' then (update_contract.attrs ->> 'noticeDays')::integer else v_row."notice_days" end;
  v_row."title" := nullif(trim(v_row."title"), '');
  if v_row."title" is null then
    raise exception 'a contract needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."counterparty_type" is not null and not false then
    raise exception 'the counterparty is unknown or not in this organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_row."owner_id" is not null and not exists (select 1 from "better_supabase"."memberships" m where m."org_id" = v_row."org_id" and m."user_id" = v_row."owner_id") then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contracts" x set
    "title" = v_row."title", "description" = v_row."description",
    "counterparty_type" = v_row."counterparty_type", "counterparty_id" = v_row."counterparty_id",
    "owner_id" = v_row."owner_id", "value" = v_row."value", "currency" = upper(v_row."currency"),
    "starts_on" = v_row."starts_on", "ends_on" = v_row."ends_on",
    "auto_renew" = coalesce(v_row."auto_renew", false), "renewal_months" = coalesce(v_row."renewal_months", 12),
    "notice_days" = coalesce(v_row."notice_days", 30), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_owner is distinct from v_row."owner_id" and v_row."owner_id" is not null then
    update "better_supabase"."reminders" x set "user_id" = v_row."owner_id"
      where x."org_id" = v_row."org_id" and x."subject_type" = 'contract'
        and x."subject_id" = v_row."id"::text and x."user_id" = v_owner
        and x."offset_minutes" = 20160;
  end if;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_contract"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_contract"(uuid, jsonb) to authenticated, service_role;

-- Moves a contract through its lifecycle. action: submit (draft to review),
-- return (review to draft), activate (review to active, for a contract signed
-- elsewhere), recall (cancels the signature request, back to review) or
-- terminate (with an optional reason). Activate, recall and terminate need
-- the manage permission.
create or replace function "better_supabase"."transition_contract"(contract_id uuid, action text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text[];
  v_to text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = transition_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  case transition_contract.action
    when 'submit' then v_from := array['draft']; v_to := 'in_review';
    when 'return' then v_from := array['in_review']; v_to := 'draft';
    when 'activate' then v_from := array['in_review']; v_to := 'active';
    when 'recall' then v_from := array['out_for_signature']; v_to := 'in_review';
    when 'terminate' then v_from := array['draft', 'in_review', 'out_for_signature', 'active']; v_to := 'terminated';
    else
      raise exception 'action must be submit, return, activate, recall or terminate' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end case;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", case when transition_contract.action in ('submit', 'return') then 'contracts.write' else 'contracts.manage' end), false)) then
    raise exception 'not allowed to move this contract' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if not (v_row."status" = any (v_from)) then
    raise exception 'the contract can''t take this step from its status' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  if v_row."status" = 'out_for_signature' and v_row."signature_request_id" is not null then
    -- The signatures trigger moves a recalled contract back to review.
    perform "better_supabase"."cancel_signature_request"(v_row."signature_request_id");
    if transition_contract.action = 'recall' then
      return "better_supabase"."get_contract"(v_row."id");
    end if;
  end if;
  return "better_supabase"."contract_apply_status"(v_row."id", v_to, transition_contract.reason);
end;
$$;
revoke execute on function "better_supabase"."transition_contract"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."transition_contract"(uuid, text, text) to authenticated, service_role;

-- Freezes the contract as a version and asks members to sign it
-- (signatures block). The caller also needs the signatures request
-- permission. Signing completes it to active; a decline or cancel returns it
-- to review.
create or replace function "better_supabase"."send_contract_for_signature"(contract_id uuid, signers uuid[], sign_order text default 'parallel', message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_version uuid;
  v_request uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contracts" x where x."id" = send_contract_for_signature.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to send contracts for signature' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if v_row."status" <> 'in_review' then
    raise exception 'only a contract in review goes out for signature' using errcode = '55000', hint = 'CONTRACT_TRANSITION_INVALID';
  end if;
  v_version := ("better_supabase"."version_insert"(
    v_row."org_id", 'contract', v_row."id"::text,
    jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'status' - 'updatedAt' - 'signatureRequestId' - 'renewedCount',
    null, 'Sent for signature', 'manual', true, auth.uid()
  ) ->> 'id')::uuid;
  v_request := ("better_supabase"."create_signature_request"(
    v_row."org_id", 'contract', v_row."id"::text,
    send_contract_for_signature.signers, v_version,
    coalesce(send_contract_for_signature.sign_order, 'parallel'), null,
    send_contract_for_signature.message
  ) ->> 'id')::uuid;
  update "better_supabase"."contracts" x set "signature_request_id" = v_request, "updated_at" = now()
    where x."id" = v_row."id";
  return "better_supabase"."contract_apply_status"(v_row."id", 'out_for_signature');
end;
$$;
revoke execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) from public, anon;
grant execute on function "better_supabase"."send_contract_for_signature"(uuid, uuid[], text, text) to authenticated, service_role;

-- A settled signature request settles the contract waiting on it.
create or replace function "better_supabase"."contract_signature_settled"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select x."id" from "better_supabase"."contracts" x
    where x."signature_request_id" = new."id" and x."status" = 'out_for_signature'
  loop
    perform "better_supabase"."contract_apply_status"(v_id, case when new."status" = 'completed' then 'active' else 'in_review' end);
  end loop;
  return new;
end;
$$;
revoke execute on function "better_supabase"."contract_signature_settled"() from public, anon, authenticated;
create trigger "bsb_contracts_signature_settled" after update of "status" on "better_supabase"."signature_requests"
  for each row when (old."status" = 'pending' and new."status" <> 'pending')
  execute function "better_supabase"."contract_signature_settled"();

create or replace function "better_supabase"."get_contract"(contract_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."contracts"%rowtype;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = get_contract.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_contract"(uuid) from public, anon;
grant execute on function "better_supabase"."get_contract"(uuid) to authenticated, service_role;

-- The contracts the caller can read, the newest first. A null tenant reads
-- every organization the caller can (a counterparty's record page).
-- renewing_before: active contracts whose notice deadline falls on or
-- before the date. before and before_id (the last row's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_contracts"(tenant uuid, status text default null, counterparty_type text default null, counterparty_id text default null, owner_id uuid default null, renewing_before date default null, before timestamptz default null, before_id uuid default null, page_size integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."contracts" y
    where (list_contracts.tenant is null or y."org_id" = list_contracts.tenant)
      and (list_contracts.status is null or y."status" = list_contracts.status)
      and (list_contracts.counterparty_type is null or (y."counterparty_type" = list_contracts.counterparty_type and y."counterparty_id" = list_contracts.counterparty_id))
      and (list_contracts.owner_id is null or y."owner_id" = list_contracts.owner_id)
      and (list_contracts.renewing_before is null or (y."status" = 'active' and case when y."ends_on" is null then null else y."ends_on" - y."notice_days" end <= list_contracts.renewing_before))
      and (list_contracts.before is null or (y."created_at", y."id") < (list_contracts.before, coalesce(list_contracts.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by y."created_at" desc, y."id" desc
    limit least(greatest(coalesce(list_contracts.page_size, 50), 1), 200)
  ) x
$$;
revoke execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_contracts"(uuid, text, text, text, uuid, date, timestamptz, uuid, integer) to authenticated, service_role;

-- The organization's contracts as a keyset page, newest first (ADR 1077). It
-- runs as the caller. filters is { status, ownerId, counterpartyType,
-- counterpartyId (each a value or a list), renewingBefore (a date: active
-- contracts whose notice deadline falls on or before it), search (title,
-- description), sort (createdAt, endsOn, startsOn, title), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contracts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contracts.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'ownerId') then
      raise exception 'facet is one of status, ownerId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'ownerId' then (coalesce(x."owner_id"::text, ''))::text end) as v
      from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'endsOn', 'startsOn', 'title') then
    raise exception 'sort is one of createdAt, endsOn, startsOn, title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."ends_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."ends_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."ends_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."ends_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."ends_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."ends_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."starts_on", date '0001-01-01') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."starts_on", date '0001-01-01'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."starts_on", date '0001-01-01') <= (v_after ->> 0)::date and ((coalesce(x."starts_on", date '0001-01-01') < (v_after ->> 0)::date) or (coalesce(x."starts_on", date '0001-01-01') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."starts_on", date '0001-01-01') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'title', x."title", 'description', x."description", 'counterpartyType', x."counterparty_type", 'counterpartyId', x."counterparty_id", 'ownerId', x."owner_id", 'status', x."status", 'value', x."value"::text, 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'autoRenew', x."auto_renew", 'renewalMonths', x."renewal_months", 'noticeDays', x."notice_days", 'noticeDeadline', case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end, 'renewedCount', x."renewed_count", 'signatureRequestId', x."signature_request_id", 'signedAt', x."signed_at", 'terminatedAt', x."terminated_at", 'terminationReason', x."termination_reason", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contracts" x
      where x."org_id" = page_contracts.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'counterpartyType' is not null and jsonb_typeof(v_filters -> 'counterpartyType') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyType') = 'array' and jsonb_array_length(v_filters -> 'counterpartyType') = 0)) or (x."counterparty_type")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyType')) else array[v_filters ->> 'counterpartyType'] end)::text[]))
        and (not (v_filters -> 'counterpartyId' is not null and jsonb_typeof(v_filters -> 'counterpartyId') <> 'null' and not (jsonb_typeof(v_filters -> 'counterpartyId') = 'array' and jsonb_array_length(v_filters -> 'counterpartyId') = 0)) or (x."counterparty_id")::text = any((case when jsonb_typeof(v_filters -> 'counterpartyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'counterpartyId')) else array[v_filters ->> 'counterpartyId'] end)::text[]))
        and (not (v_filters -> 'renewingBefore' is not null and jsonb_typeof(v_filters -> 'renewingBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'renewingBefore') = 'array' and jsonb_array_length(v_filters -> 'renewingBefore') = 0)) or (x."status" = 'active' and case when x."ends_on" is null then null else x."ends_on" - x."notice_days" end <= (v_filters ->> 'renewingBefore')::date))
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contracts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contracts"(uuid, jsonb) to authenticated, service_role;

-- Renews or expires the active contracts that reached their end date: an
-- auto-renewing contract moves ends_on by its renewal period, any other
-- expires. Run it daily from a job; it returns the counts.
create or replace function "better_supabase"."run_contract_renewals"(as_of date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(run_contract_renewals.as_of, current_date);
  v_row "better_supabase"."contracts"%rowtype;
  v_renewed integer := 0;
  v_expired integer := 0;
begin
  for v_row in
    select * from "better_supabase"."contracts" x
    where x."status" = 'active' and x."ends_on" < v_today
    for update skip locked
  loop
    if v_row."auto_renew" then
      while v_row."ends_on" < v_today loop
        v_row."ends_on" := (v_row."ends_on" + make_interval(months => v_row."renewal_months"))::date;
        v_row."renewed_count" := v_row."renewed_count" + 1;
      end loop;
      update "better_supabase"."contracts" x set "ends_on" = v_row."ends_on", "renewed_count" = v_row."renewed_count", "updated_at" = now()
        where x."id" = v_row."id";
      perform "better_supabase"."contract_schedule_renewal"(v_row."id");
      null;
      v_renewed := v_renewed + 1;
    else
      perform "better_supabase"."contract_apply_status"(v_row."id", 'expired');
      v_expired := v_expired + 1;
    end if;
  end loop;
  return jsonb_build_object('renewed', v_renewed, 'expired', v_expired);
end;
$$;
revoke execute on function "better_supabase"."run_contract_renewals"(date) from public, anon, authenticated;
grant execute on function "better_supabase"."run_contract_renewals"(date) to service_role;

-- Adds an obligation to a contract, or changes one (obligation_id).
create or replace function "better_supabase"."upsert_contract_obligation"(contract_id uuid, title text, due_on date default null, owner_id uuid default null, description text default null, obligation_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_contract "better_supabase"."contracts"%rowtype;
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_contract from "better_supabase"."contracts" x where x."id" = upsert_contract_obligation.contract_id;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_contract."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_contract."org_id", 'contracts.read'), false))) then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_contract."org_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_contract_obligation.title), '') is null then
    raise exception 'an obligation needs a title' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.owner_id is not null and not exists (select 1 from "better_supabase"."memberships" m where m."org_id" = v_contract."org_id" and m."user_id" = upsert_contract_obligation.owner_id) then
    raise exception 'the owner must be a member of the organization' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if upsert_contract_obligation.obligation_id is null then
    insert into "better_supabase"."contract_obligations" ("org_id", "contract_id", "title", "description", "due_on", "owner_id")
    values (v_contract."org_id", v_contract."id", trim(upsert_contract_obligation.title), nullif(trim(upsert_contract_obligation.description), ''), upsert_contract_obligation.due_on, upsert_contract_obligation.owner_id)
    returning * into v_row;
  else
    update "better_supabase"."contract_obligations" x set "title" = trim(upsert_contract_obligation.title), "description" = nullif(trim(upsert_contract_obligation.description), ''),
      "due_on" = upsert_contract_obligation.due_on, "owner_id" = upsert_contract_obligation.owner_id, "updated_at" = now()
      where x."id" = upsert_contract_obligation.obligation_id and x."contract_id" = v_contract."id"
      returning * into v_row;
    if not found then
      raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
    end if;
  end if;
  if upsert_contract_obligation.obligation_id is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_contract_obligation"(uuid, text, date, uuid, text, uuid) to authenticated, service_role;

-- Marks an obligation open, done or waived. Its owner may mark it too.
create or replace function "better_supabase"."set_contract_obligation_status"(obligation_id uuid, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  update "better_supabase"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_contract_obligation_status"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."delete_contract_obligation"(obligation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = delete_contract_obligation.obligation_id;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'contracts.write'), false)) then
    raise exception 'not allowed to change contract obligations' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  delete from "better_supabase"."contract_obligations" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."delete_contract_obligation"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_contract_obligation"(uuid) to authenticated, service_role;

-- The obligations the caller can read, the earliest due first.
create or replace function "better_supabase"."list_contract_obligations"(tenant uuid, contract_id uuid default null, owner_id uuid default null, open_only boolean default false, due_before date default null, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."due_on" nulls last, x."created_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."contract_obligations" y
    where y."org_id" = list_contract_obligations.tenant
      and (list_contract_obligations.contract_id is null or y."contract_id" = list_contract_obligations.contract_id)
      and (list_contract_obligations.owner_id is null or y."owner_id" = list_contract_obligations.owner_id)
      and (not coalesce(list_contract_obligations.open_only, false) or y."status" = 'open')
      and (list_contract_obligations.due_before is null or y."due_on" <= list_contract_obligations.due_before)
    order by y."due_on" nulls last, y."created_at"
    limit least(greatest(coalesce(list_contract_obligations.page_size, 100), 1), 500)
  ) x
$$;
revoke execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) from public, anon;
grant execute on function "better_supabase"."list_contract_obligations"(uuid, uuid, uuid, boolean, date, integer) to authenticated, service_role;

-- The organization's contract obligations as a keyset page, the earliest due
-- first (ADR 1077). It runs as the caller. filters is { contractId, ownerId,
-- status (each a value or a list), dueBefore (a date), search (title,
-- description), sort (dueOn, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_contract_obligations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_contract_obligations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'contractId') then
      raise exception 'facet is one of status, contractId' using errcode = '22023', hint = 'CONTRACT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'contractId' then (x."contract_id"::text)::text end) as v
      from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueOn', 'createdAt') then
    raise exception 'sort is one of dueOn, createdAt' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."due_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (coalesce(x."due_on", date '9999-12-31') <= (v_after ->> 0)::date and ((coalesce(x."due_on", date '9999-12-31') < (v_after ->> 0)::date) or (coalesce(x."due_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."due_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'contractId', x."contract_id", 'title', x."title", 'description', x."description", 'dueOn', x."due_on", 'ownerId', x."owner_id", 'status', x."status", 'overdue', (x."status" = 'open' and x."due_on" < current_date), 'completedAt', x."completed_at", 'completedBy', x."completed_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."contract_obligations" x
      where x."org_id" = page_contract_obligations.tenant
        and (not (v_filters -> 'contractId' is not null and jsonb_typeof(v_filters -> 'contractId') <> 'null' and not (jsonb_typeof(v_filters -> 'contractId') = 'array' and jsonb_array_length(v_filters -> 'contractId') = 0)) or x."contract_id" = any((case when jsonb_typeof(v_filters -> 'contractId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'contractId')) else array[v_filters ->> 'contractId'] end)::uuid[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'dueBefore' is not null and jsonb_typeof(v_filters -> 'dueBefore') <> 'null' and not (jsonb_typeof(v_filters -> 'dueBefore') = 'array' and jsonb_array_length(v_filters -> 'dueBefore') = 0)) or x."due_on" <= (v_filters ->> 'dueBefore')::date)
        and (v_search is null or x."title" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_contract_obligations"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."contracts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contracts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contracts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contracts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."contract_obligations" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."contract_obligations" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."contract_obligations" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."contract_obligations" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."contracts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."contract_obligations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_125_contracts.sql
-- better-supabase module: contracts
-- @bsb-block-data contracts
-- @bsb-hash sha256:b1a7e96abf128612c48aa98934154eba84d8f10a54de419c4b896cafe5a2a268
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('contracts', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
