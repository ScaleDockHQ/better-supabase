-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:081eb8ee7d4d891c724a7670972bd0d1ca7afad34de05cb38f0b6a5556758860
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table "better_supabase"."record_shares" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null constraint bsb_record_shares_subject_type_check
    check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id"   text        not null constraint bsb_record_shares_subject_id_check
    check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id"      uuid        not null references auth.users (id) on delete cascade,
  "level"        text        not null default 'read' constraint bsb_record_shares_level_check
    check ("level" in ('read', 'write')),
  "granted_by"   uuid,
  "expires_at"   timestamptz,
  "created_at"   timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "subject_id", "user_id")
);

create index "record_shares_user_idx"
  on "better_supabase"."record_shares" ("user_id", "subject_type", "tenant_id");

alter table "better_supabase"."record_shares"
  enable row level security;

revoke all on "better_supabase"."record_shares" from public, anon, authenticated;

grant select on "better_supabase"."record_shares" to authenticated;

grant all on "better_supabase"."record_shares" to service_role;

create policy bsb_record_shares_read on "better_supabase"."record_shares"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function "better_supabase"."record_share_guard"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if (case new."subject_type"
      when 'work_item' then 'tasks.share'
      else null
    end) is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if (case new."subject_type"
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (new."subject_id")::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (new."subject_id")::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (new."subject_id")::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (new."subject_id")::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (new."subject_id")::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (new."subject_id")::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (new."subject_id")::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (new."subject_id")::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (new."subject_id")::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (new."subject_id")::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (new."subject_id")::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (new."subject_id")::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (new."subject_id")::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (new."subject_id")::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (new."subject_id")::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (new."subject_id")::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (new."subject_id")::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (new."subject_id")::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (new."subject_id")::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (new."subject_id")::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (new."subject_id")::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (new."subject_id")::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (new."subject_id")::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (new."subject_id")::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (new."subject_id")::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (new."subject_id")::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (new."subject_id")::uuid)
      when 'subscription' then (select s."tenant_id"::text from "better_supabase"."subscriptions" s where s."id" = (new."subject_id")::uuid)
      when 'value_wallet' then (select s."tenant_id"::text from "better_supabase"."value_wallets" s where s."id" = (new."subject_id")::uuid)
      when 'custom_object_record' then (select s."tenant_id"::text from "better_supabase"."custom_object_records" s where s."id" = (new."subject_id")::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (new."subject_id")::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (new."subject_id")::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (new."subject_id")::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (new."subject_id")::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (new."subject_id")::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (new."subject_id")::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (new."subject_id")::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (new."subject_id")::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (new."subject_id")::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (new."subject_id")::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (new."subject_id")::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (new."subject_id")::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (new."subject_id")::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (new."subject_id")::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (new."subject_id")::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (new."subject_id")::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (new."subject_id")::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (new."subject_id")::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (new."subject_id")::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (new."subject_id")::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (new."subject_id")::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (new."subject_id")::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (new."subject_id")::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (new."subject_id")::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (new."subject_id")::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (new."subject_id")::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (new."subject_id")::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (new."subject_id")::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (new."subject_id")::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (new."subject_id")::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (new."subject_id")::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (new."subject_id")::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (new."subject_id")::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (new."subject_id")::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (new."subject_id")::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (new."subject_id")::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (new."subject_id")::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (new."subject_id")::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (new."subject_id")::uuid)
      else null::text
    end) is distinct from new."tenant_id"::text then
    raise exception 'the record does not exist in this organization' using errcode = 'P0002', hint = 'RECORD_SHARE_RECORD_NOT_FOUND';
  end if;
  if better_supabase.organization_member_role(new."tenant_id", new."user_id") is null then
    raise exception 'only a member of the organization can be given a share' using errcode = '22023', hint = 'RECORD_SHARE_NOT_A_MEMBER';
  end if;
  return new;
end;
$$;

create trigger "bsb_record_shares_guard"
  before insert or update of "tenant_id",
    "subject_type", "subject_id", "user_id" on "better_supabase"."record_shares"
  for each row
  execute function "better_supabase"."record_share_guard"();

revoke execute on function "better_supabase"."record_share_guard"() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function "better_supabase"."shared_record_ids" (
  subject_type text,
  level        text default 'read'
)
  returns setof text
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select x."subject_id"
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and x."subject_type" = shared_record_ids.subject_type
    and (x."expires_at" is null or x."expires_at" > now())
    and (shared_record_ids.level = 'read' or x."level" = 'write')
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;

revoke execute on function "better_supabase"."shared_record_ids"(text, text) from public, anon;

grant execute
  on function "better_supabase"."shared_record_ids"(text, text)
  to authenticated, service_role;

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function "better_supabase"."record_shared" (
  tenant       text,
  subject_type text,
  subject_id   text,
  level        text default 'read'
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select exists (
    select 1 from "better_supabase"."record_shares" x
    where x."user_id" = (select auth.uid())
      and x."tenant_id"::text = record_shared.tenant
      and x."subject_type" = record_shared.subject_type
      and x."subject_id" = record_shared.subject_id
      and (x."expires_at" is null or x."expires_at" > now())
      and (record_shared.level = 'read' or x."level" = 'write')
      and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
  )
$$;

revoke execute
  on function "better_supabase"."record_shared"(text, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."record_shared"(text, text, text, text)
  to authenticated, service_role;

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function "better_supabase"."share_record" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  grantee      uuid,
  level        text        default 'read',
  expires_at   timestamptz default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_key text := (case share_record.subject_type
      when 'work_item' then 'tasks.share'
      else null
    end);
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_key is null then
    raise exception 'this record type does not take shares' using errcode = '22023', hint = 'RECORD_SHARE_TYPE_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, v_key), false)) then
    raise exception 'not allowed to share this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.level not in ('read', 'write') then
    raise exception 'level is read or write' using errcode = '22023', hint = 'RECORD_SHARE_LEVEL_INVALID';
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and (case share_record.subject_type
      when 'work_item' then 'tasks.write'
      else null
    end) is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', share_record.tenant, (case share_record.subject_type
      when 'work_item' then 'tasks.write'
      else null
    end)), false)) then
    raise exception 'not allowed to share write access to this record' using errcode = '42501', hint = 'RECORD_SHARE_FORBIDDEN';
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    raise exception 'expires_at must be in the future' using errcode = '22023', hint = 'RECORD_SHARE_EXPIRES_IN_PAST';
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    raise exception 'share with someone else' using errcode = '22023', hint = 'RECORD_SHARE_SELF';
  end if;
  insert into "better_supabase"."record_shares" as x ("tenant_id", "subject_type", "subject_id", "user_id", "level", "granted_by", "expires_at")
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict ("tenant_id", "subject_type", "subject_id", "user_id") do update set
    "level" = excluded."level",
    "granted_by" = excluded."granted_by",
    "expires_at" = excluded."expires_at"
  returning * into v_row;
  perform "better_supabase".emit_event('record_share.created', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at"), 'record-shares/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/record-shares');
  perform better_supabase.audit_event(
    event_type => 'record_share.created',
    category => 'access',
    target_type => 'record_share',
    record_id => v_row."id"::text,
    summary => 'shared ' || v_row."subject_type" || '/' || v_row."subject_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'grantedBy', v_row."granted_by", 'expiresAt', v_row."expires_at", 'createdAt', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz)
  from public, anon;

grant execute
  on function "better_supabase"."share_record"(uuid, text, text, uuid, text, timestamptz)
  to authenticated, service_role;

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function "better_supabase"."revoke_record_share" (
  share_id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."record_shares"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."record_shares" x where x."id" = revoke_record_share.share_id for update;
  if not found or not (v_row."granted_by" is not distinct from auth.uid() and auth.uid() is not null
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", (case v_row."subject_type"
      when 'work_item' then 'tasks.share'
      else null
    end)), false))) then
    return false;
  end if;
  delete from "better_supabase"."record_shares" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('record_share.revoked', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at"), 'record-shares/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/record-shares');
  perform better_supabase.audit_event(
    event_type => 'record_share.revoked',
    category => 'access',
    target_type => 'record_share',
    record_id => v_row."id"::text,
    summary => 'revoked the share of ' || v_row."subject_type" || '/' || v_row."subject_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'userId', v_row."user_id", 'level', v_row."level", 'expiresAt', v_row."expires_at")
  );
  return true;
end;
$$;

revoke execute on function "better_supabase"."revoke_record_share"(uuid) from public, anon;

grant execute
  on function "better_supabase"."revoke_record_share"(uuid)
  to authenticated, service_role;

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function "better_supabase"."list_record_shares" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_key text := (case list_record_shares.subject_type
      when 'work_item' then 'tasks.share'
      else null
    end);
  v_tenant text := (case list_record_shares.subject_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'subscription' then (select s."tenant_id"::text from "better_supabase"."subscriptions" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'value_wallet' then (select s."tenant_id"::text from "better_supabase"."value_wallets" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'custom_object_record' then (select s."tenant_id"::text from "better_supabase"."custom_object_records" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (list_record_shares.subject_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (list_record_shares.subject_id)::uuid)
      else null::text
    end);
begin
  if v_key is null or v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant::uuid, v_key), false)) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."record_shares" x
    where x."tenant_id"::text = v_tenant
      and x."subject_type" = list_record_shares.subject_type
      and x."subject_id" = list_record_shares.subject_id
  );
end;
$$;

revoke execute on function "better_supabase"."list_record_shares"(text, text) from public, anon;

grant execute
  on function "better_supabase"."list_record_shares"(text, text)
  to authenticated, service_role;

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function "better_supabase"."list_shared_with_me" (
  subject_type text default null
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id"::text, 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'userId', x."user_id", 'level', x."level", 'grantedBy', x."granted_by", 'expiresAt', x."expires_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."record_shares" x
  where x."user_id" = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x."subject_type" = list_shared_with_me.subject_type)
    and (x."expires_at" is null or x."expires_at" > now())
    and x."tenant_id" = any(array(select better_supabase.member_organization_ids()))
$$;

revoke execute on function "better_supabase"."list_shared_with_me"(text) from public, anon;

grant execute
  on function "better_supabase"."list_shared_with_me"(text)
  to authenticated, service_role;

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.

create policy bsb_record_shares_write on "better_supabase"."work_items"
  for update
  to authenticated
  using
    (("id" = any(array(select better_supabase.try_column_type(r, null::uuid) from
    "better_supabase"."shared_record_ids"('work_item', 'write') r))) and
    (select better_supabase.actor_may_write()))
  with
    check
    (("id" = any(array(select better_supabase.try_column_type(r, null::uuid) from
    "better_supabase"."shared_record_ids"('work_item', 'write') r))) and
    (select better_supabase.actor_may_write()));

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."record_shares_subject_merge" (
  subject_table text,
  keep          text,
  drop          text
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text;
  v_keep text := keep;
  v_drop text := drop;
begin
  for v_type in select unnest(case subject_table when 'better_supabase.work_items' then array['work_item'] else '{}'::text[] end) loop
    delete from "better_supabase"."record_shares" x where x."subject_type" = v_type and x."subject_id" = v_drop and exists (select 1 from "better_supabase"."record_shares" y where y."subject_type" = v_type and y."subject_id" = v_keep and y."user_id" is not distinct from x."user_id");
    update "better_supabase"."record_shares" x set "subject_id" = v_keep where x."subject_type" = v_type and x."subject_id" = v_drop;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."record_shares_subject_merge"(text, text, text)
  from public, anon, authenticated;

comment on function "better_supabase"."record_shares_subject_merge"(text, text, text) is
  'better-supabase:subject-merge';

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."record_shares"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."record_shares"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."record_shares"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."record_shares"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What record-shares declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_record_shares"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"record-shares","level":3,"tables":[
  {"name":"better_supabase.record_shares","table":"\"better_supabase\".\"record_shares\"","user":"user_id","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_record_shares"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_record_shares"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.record_shares deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"record_share","event_prefix":"record_share"}');

-- blocks.record-shares.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."shared_record_ids" (
  subject_type text,
  level        text default 'read'
)
  returns setof text
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select * from "better_supabase"."shared_record_ids"($1, $2) $$;

revoke execute on function "api"."shared_record_ids"(text, text) from public, anon;

grant execute on function "api"."shared_record_ids"(text, text) to authenticated, service_role;

create or replace function "api"."record_shared" (
  tenant       text,
  subject_type text,
  subject_id   text,
  level        text default 'read'
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_shared"($1, $2, $3, $4) $$;

revoke execute on function "api"."record_shared"(text, text, text, text) from public, anon;

grant execute
  on function "api"."record_shared"(text, text, text, text)
  to authenticated, service_role;

create or replace function "api"."share_record" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  grantee      uuid,
  level        text        default 'read',
  expires_at   timestamptz default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."share_record"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."share_record"(uuid, text, text, uuid, text, timestamptz)
  from public, anon;

grant execute
  on function "api"."share_record"(uuid, text, text, uuid, text, timestamptz)
  to authenticated, service_role;

create or replace function "api"."revoke_record_share" (
  share_id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."revoke_record_share"($1) $$;

revoke execute on function "api"."revoke_record_share"(uuid) from public, anon;

grant execute on function "api"."revoke_record_share"(uuid) to authenticated, service_role;

create or replace function "api"."list_record_shares" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_record_shares"($1, $2) $$;

revoke execute on function "api"."list_record_shares"(text, text) from public, anon;

grant execute on function "api"."list_record_shares"(text, text) to authenticated, service_role;

create or replace function "api"."list_shared_with_me" (
  subject_type text default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_shared_with_me"($1) $$;

revoke execute on function "api"."list_shared_with_me"(text) from public, anon;

grant execute on function "api"."list_shared_with_me"(text) to authenticated, service_role;
