-- better-supabase module: state-machine
-- @bsb-block state-machine@5 managed
-- @bsb-hash sha256:629498aa1ad962aed23ccb7f814665d07d318e305e6980b7799258032b45851f
-- Allowed status transitions as the caller, a history row and a <record>.status_changed event. A machine can also write a stages timeline and keep a lifecycle row (pause, flags, pinned version). Each machine is a subject table named in options.machines, or a config.recordTypes type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."status_history" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null,
  "subject_id"   text        not null,
  "from_status"  text,
  "to_status"    text        not null,
  "actor_id"     uuid,
  "actor_name"   text,
  "actor_email"  text        constraint "bsb_status_history_actor_email_lower"
    check ("actor_email" = lower("actor_email")),
  "ip_address"   inet,
  "user_agent"   text,
  "reason"       text,
  "created_at"   timestamptz not null default now()
);

create or replace function better_supabase.bsb_record_visible (
  p_table  text,
  p_column text,
  p_id     text
)
  returns boolean
  language plpgsql
  stable
  set search_path = ''
  as $$
declare
  v_found boolean;
begin
  execute format('select exists (select 1 from %1$s s where s.%2$I = better_supabase.try_column_type($1, (null::%1$s).%2$I))', p_table::regclass, p_column)
    into v_found using p_id;
  return coalesce(v_found, false);
end;
$$;

revoke execute on function better_supabase.bsb_record_visible(text, text, text) from public, anon;

grant execute
  on function better_supabase.bsb_record_visible(text, text, text)
  to authenticated, service_role;

create index status_history_subject_idx
  on "better_supabase"."status_history" ("subject_type", "subject_id", "created_at" desc, "id" desc);

alter table "better_supabase"."status_history"
  enable row level security;

revoke all on "better_supabase"."status_history" from public, anon, authenticated;

grant select on "better_supabase"."status_history" to authenticated;

grant all on "better_supabase"."status_history" to service_role;

create policy bsb_status_history_read on "better_supabase"."status_history"
  for select
  to authenticated
  using (case "better_supabase"."status_history"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'usage_lease' then
        better_supabase.bsb_record_visible('"better_supabase"."usage_leases"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'purchase_order' then
        better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'purchase_requisition' then
        better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'transfer' then
        better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'stock_count' then
        better_supabase.bsb_record_visible('"better_supabase"."stock_counts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order' then
        better_supabase.bsb_record_visible('"better_supabase"."orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'fulfillment' then
        better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order_payment' then
        better_supabase.bsb_record_visible('"better_supabase"."order_payments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order_refund' then
        better_supabase.bsb_record_visible('"better_supabase"."order_refunds"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'return' then
        better_supabase.bsb_record_visible('"better_supabase"."order_returns"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'cart' then
        better_supabase.bsb_record_visible('"better_supabase"."carts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'quote' then
        better_supabase.bsb_record_visible('"better_supabase"."quotes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'invoice' then
        better_supabase.bsb_record_visible('"better_supabase"."invoices"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'application' then
        better_supabase.bsb_record_visible('"better_supabase"."applications"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'job_opening' then
        better_supabase.bsb_record_visible('"better_supabase"."job_openings"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'employee' then
        better_supabase.bsb_record_visible('"better_supabase"."employees"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'billing_charge' then
        better_supabase.bsb_record_visible('"better_supabase"."billing_charges"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'hours_approval' then
        better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'work_order' then
        better_supabase.bsb_record_visible('"better_supabase"."work_orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'dispatch_booking' then
        better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shipment' then
        better_supabase.bsb_record_visible('"better_supabase"."shipments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'contract' then
        better_supabase.bsb_record_visible('"better_supabase"."contracts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'contract_obligation' then
        better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift' then
        better_supabase.bsb_record_visible('"better_supabase"."shifts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift_assignment' then
        better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift_swap' then
        better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'accounting_entry' then
        better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_batch' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_batches"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_batch_item' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'bank_transaction' then
        better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payroll_run' then
        better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq' then
        better_supabase.bsb_record_visible('"better_supabase"."rfqs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq_quote' then
        better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq_supplier' then
        better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'time_rule_run' then
        better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment' then
        better_supabase.bsb_record_visible('"better_supabase"."payments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_refund' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_dispute' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_mandate' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_payout' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_payouts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'credit_grant' then
        better_supabase.bsb_record_visible('"better_supabase"."credit_grants"', 'id',
        "better_supabase"."status_history"."subject_id")
      else false
    end);

create table "better_supabase"."status_stages" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "subject_type" text        not null,
  "subject_id"   text        not null,
  "label"        text        not null,
  "outcome"      text,
  "display"      integer     not null,
  "cleared_at"   timestamptz,
  "created_at"   timestamptz not null default now()
);

create index status_stages_subject_idx
  on "better_supabase"."status_stages" ("subject_type", "subject_id");

alter table "better_supabase"."status_stages"
  enable row level security;

revoke all on "better_supabase"."status_stages" from public, anon, authenticated;

grant select on "better_supabase"."status_stages" to authenticated;

grant all on "better_supabase"."status_stages" to service_role;

create policy bsb_status_stages_read on "better_supabase"."status_stages"
  for select
  to authenticated
  using (case "better_supabase"."status_stages"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."status_stages"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."status_stages"."subject_id")
      else false
    end);

create table "better_supabase"."subject_lifecycles" (
  "id"               uuid        primary key default gen_random_uuid(),
  "tenant_id"        uuid        not null,
  "subject_type"     text        not null,
  "subject_id"       text        not null,
  "version"          integer     not null default 1,
  "flags"            text[]      not null default '{}',
  "paused_at"        timestamptz,
  "pause_expires_at" timestamptz,
  "pause_reason"     text,
  "paused_by"        uuid,
  "created_at"       timestamptz not null default now(),
  "updated_at"       timestamptz not null default now(),
  unique ("subject_type", "subject_id")
);

create index subject_lifecycles_paused_idx
  on "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type")
  where "paused_at" is not null;

alter table "better_supabase"."subject_lifecycles"
  enable row level security;

revoke all on "better_supabase"."subject_lifecycles" from public, anon, authenticated;

grant select on "better_supabase"."subject_lifecycles" to authenticated;

grant all on "better_supabase"."subject_lifecycles" to service_role;

create policy bsb_subject_lifecycles_read on "better_supabase"."subject_lifecycles"
  for select
  to authenticated
  using (case "better_supabase"."subject_lifecycles"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."subject_lifecycles"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."subject_lifecycles"."subject_id")
      else false
    end);

-- The workflow-editor version a workflow machine's record follows.
alter table "better_supabase"."subject_lifecycles"
  add column "workflow_version_id" uuid references "better_supabase"."workflow_versions" ("id")
    on delete set null;

create index "subject_lifecycles_workflow_version_idx"
  on "better_supabase"."subject_lifecycles" ("workflow_version_id");

-- A workflow version's graph as a machine: { initial, order, transitions }.
-- Stages are the nodes with a string config.stage, in graph order; a path
-- from one stage to the next through nodes without a stage is a transition,
-- as are the stages a stage's config.returnsTo lists. initial is the trigger's
-- own stage, else the nearest stage after a trigger, else the first stage.
-- Null when the version doesn't exist.
create or replace function "better_supabase"."lifecycle_graph" (
  version_id uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with recursive g as (
    select (select v."graph" from "better_supabase"."workflow_versions" v where v."id" = lifecycle_graph.version_id) as graph
  ),
  nodes as (
    select n.value ->> 'id' as id, n.value ->> 'kind' as kind,
      case when jsonb_typeof(n.value -> 'config' -> 'stage') = 'string' then n.value -> 'config' ->> 'stage' end as stage,
      case when jsonb_typeof(n.value -> 'config' -> 'returnsTo') = 'array' then n.value -> 'config' -> 'returnsTo' else '[]'::jsonb end as back,
      n.ord
    from g, jsonb_array_elements(case when jsonb_typeof(g.graph -> 'nodes') = 'array' then g.graph -> 'nodes' else '[]'::jsonb end) with ordinality n (value, ord)
  ),
  edges as (
    select e.value ->> 'source' as source, e.value ->> 'target' as target
    from g, jsonb_array_elements(case when jsonb_typeof(g.graph -> 'edges') = 'array' then g.graph -> 'edges' else '[]'::jsonb end) e (value)
  ),
  walk (origin, node, depth) as (
    select o.id, e.target, 1
    from nodes o join edges e on e.source = o.id
    where o.stage is not null or o.kind = 'trigger'
    union
    select w.origin, e.target, w.depth + 1
    from walk w
    join nodes m on m.id = w.node and m.stage is null
    join edges e on e.source = w.node
    where w.depth < 100
  ),
  reached as (
    select o.kind as origin_kind, o.stage as from_stage, t.stage as to_stage, min(w.depth) as depth, min(t.ord) as ord
    from walk w
    join nodes o on o.id = w.origin
    join nodes t on t.id = w.node
    where t.stage is not null
    group by o.kind, o.stage, t.stage
  ),
  stages as (
    select n.stage, min(n.ord) as ord from nodes n where n.stage is not null group by n.stage
  ),
  moves as (
    select r.from_stage, r.to_stage from reached r
    where r.from_stage is not null and r.from_stage <> r.to_stage
    union
    select n.stage, b.value #>> '{}'
    from nodes n, jsonb_array_elements(n.back) b (value)
    where n.stage is not null and jsonb_typeof(b.value) = 'string'
      and b.value #>> '{}' <> n.stage
      and exists (select 1 from stages s where s.stage = b.value #>> '{}')
  )
  select jsonb_build_object(
    'initial', coalesce(
      (select n.stage from nodes n where n.kind = 'trigger' and n.stage is not null order by n.ord limit 1),
      (select r.to_stage from reached r where r.origin_kind = 'trigger' and r.from_stage is null order by r.depth, r.ord limit 1),
      (select s.stage from stages s order by s.ord limit 1)),
    'order', coalesce((select jsonb_agg(s.stage order by s.ord) from stages s), '[]'::jsonb),
    'transitions', coalesce((select jsonb_object_agg(m.from_stage, m.targets)
      from (select x.from_stage, jsonb_agg(distinct x.to_stage order by x.to_stage) as targets from moves x group by x.from_stage) m), '{}'::jsonb))
  from g
  where g.graph is not null
$$;

revoke execute on function "better_supabase"."lifecycle_graph"(uuid) from public, anon;

grant execute on function "better_supabase"."lifecycle_graph"(uuid) to authenticated, service_role;

create or replace function better_supabase.bsb_transition_work_item()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'INSERT' then
    if new."state" is null then
      new."state" := 'backlog';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."state" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'work_item', new."id"::text, null::text, new."state"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."state" is not distinct from old."state" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."state"::text when 'triage' then new."state"::text = any ('{backlog,unstarted,started,completed,canceled}'::text[]) when 'backlog' then new."state"::text = any ('{triage,unstarted,started,completed,canceled}'::text[]) when 'unstarted' then new."state"::text = any ('{triage,backlog,started,completed,canceled}'::text[]) when 'started' then new."state"::text = any ('{triage,backlog,unstarted,completed,canceled}'::text[]) when 'completed' then new."state"::text = any ('{triage,backlog,unstarted,started,canceled}'::text[]) when 'canceled' then new."state"::text = any ('{triage,backlog,unstarted,started,completed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'work_item', new."id"::text, old."state"::text, new."state"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('work_item.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'work_item', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."state"::text, 'to', new."state"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/work_item/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$$;

create or replace function better_supabase.bsb_insert_status_work_item()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if current_user::text = any (array['anon', 'authenticated'])
    and new."state"::text not in ('backlog', 'triage', 'unstarted', 'started', 'completed', 'canceled')
    and not (better_supabase.import_run() is not null) then
    raise exception 'a new record can''t start in that status' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  return new;
end;
$$;

revoke execute
  on function better_supabase.bsb_insert_status_work_item()
  from public, anon, authenticated;

create trigger bsb_transition_work_item
  before insert or update of "state" on "better_supabase"."work_items"
  for each row
  execute function better_supabase.bsb_transition_work_item();

create trigger bsb_insert_status_work_item
  before insert on "better_supabase"."work_items"
  for each row
  execute function better_supabase.bsb_insert_status_work_item();

create or replace function better_supabase.bsb_transition_change_request()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_op jsonb;
  v_flag text;
  v_flags text[];
  v_until timestamptz;
  v_paused boolean;
  v_version uuid;
  v_number integer;
  v_graph jsonb;
begin
  if tg_op = 'INSERT' then
    select v."id", v."version" into v_version, v_number
    from "better_supabase"."workflow_versions" v
    join "better_supabase"."workflow_definitions" d on d."id" = v."definition_id"
    where d."slug" = 'change-requests'
      and v."status"::text = 'published'
      and (d."tenant_id"::text = new."organization_id"::text or d."scope"::text = 'system')
    order by d."tenant_id" is null, v."version" desc
    limit 1;
    if v_version is null then
      raise exception 'the machine''s workflow has no published version' using errcode = '55000', hint = 'STATE_LIFECYCLE_UNPUBLISHED';
    end if;
    v_graph := "better_supabase"."lifecycle_graph"(v_version);
    if new."status" is null then
      new."status" := v_graph ->> 'initial';
    end if;
    if new."status" is null or not ((v_graph -> 'order') ? new."status"::text) then
      raise exception 'that status is not a stage of the machine''s workflow' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
    end if;
    
    insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "workflow_version_id")
    values (new."organization_id", 'change_request', new."id"::text, v_number, v_version)
    on conflict ("subject_type", "subject_id") do update set
      "version" = excluded."version",
      "workflow_version_id" = excluded."workflow_version_id",
      "updated_at" = now();
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    v_op := nullif(current_setting('better_supabase.lifecycle_op', true), '')::jsonb;
    if v_op is not null and v_op ->> 'machine' = 'change_request' and v_op ->> 'id' = new."id"::text then
      case v_op ->> 'op'
        when 'pause' then
          if (v_op ->> 'until') is not null and (v_op ->> 'until')::timestamptz <= now() then
            raise exception 'a pause must end in the future' using errcode = '22023', hint = 'STATE_PAUSE_INVALID';
          end if;
          insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "paused_at", "pause_expires_at", "pause_reason", "paused_by")
          values (new."organization_id", 'change_request', new."id"::text, 1, now(), (v_op ->> 'until')::timestamptz, nullif(v_op ->> 'reason', ''), auth.uid())
          on conflict ("subject_type", "subject_id") do update set
            "paused_at" = excluded."paused_at",
            "pause_expires_at" = excluded."pause_expires_at",
            "pause_reason" = excluded."pause_reason",
            "paused_by" = excluded."paused_by",
            "updated_at" = now();
          perform set_config('better_supabase.lifecycle_changed', '1', true);
          perform "better_supabase".emit_event('change_request.status_paused', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'until', v_op ->> 'until', 'reason', nullif(v_op ->> 'reason', '')), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
        when 'resume' then
          update "better_supabase"."subject_lifecycles" set "paused_at" = null, "pause_expires_at" = null, "pause_reason" = null, "paused_by" = null, "updated_at" = now()
          where "subject_type" = 'change_request' and "subject_id" = new."id"::text and "paused_at" is not null;
          if found then
            perform set_config('better_supabase.lifecycle_changed', '1', true);
            perform "better_supabase".emit_event('change_request.status_resumed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
          end if;
        when 'flag' then
          v_flag := v_op ->> 'flag';
          if v_flag is null or not (v_flag = any ('{}'::text[])) then
            raise exception 'the machine has no such flag' using errcode = '22023', hint = 'STATE_FLAG_UNKNOWN';
          end if;
          select coalesce("flags", '{}') into v_flags from "better_supabase"."subject_lifecycles" where "subject_type" = 'change_request' and "subject_id" = new."id"::text for update;
          v_flags := coalesce(v_flags, '{}');
          if coalesce((v_op ->> 'enabled')::boolean, false) is distinct from (v_flag = any (v_flags)) then
            v_flags := case when coalesce((v_op ->> 'enabled')::boolean, false)
              then v_flags || v_flag else array_remove(v_flags, v_flag) end;
            insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "flags")
            values (new."organization_id", 'change_request', new."id"::text, 1, v_flags)
            on conflict ("subject_type", "subject_id") do update set
              "flags" = excluded."flags",
              "updated_at" = now();
            perform set_config('better_supabase.lifecycle_changed', '1', true);
            perform "better_supabase".emit_event('change_request.status_flagged', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'flag', v_flag, 'enabled', coalesce((v_op ->> 'enabled')::boolean, false)), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
          end if;
        else
          raise exception 'unknown lifecycle change' using errcode = '22023', hint = 'STATE_LIFECYCLE_INVALID';
      end case;
    end if;
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  select "workflow_version_id" into v_version from "better_supabase"."subject_lifecycles"
  where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
  if v_version is null then
    select v."id", v."version" into v_version, v_number
    from "better_supabase"."workflow_versions" v
    join "better_supabase"."workflow_definitions" d on d."id" = v."definition_id"
    where d."slug" = 'change-requests'
      and v."status"::text = 'published'
      and (d."tenant_id"::text = new."organization_id"::text or d."scope"::text = 'system')
    order by d."tenant_id" is null, v."version" desc
    limit 1;
    if v_version is null then
      raise exception 'the machine''s workflow has no published version' using errcode = '55000', hint = 'STATE_LIFECYCLE_UNPUBLISHED';
    end if;
    insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "workflow_version_id")
    values (new."organization_id", 'change_request', new."id"::text, v_number, v_version)
    on conflict ("subject_type", "subject_id") do update set
      "version" = excluded."version",
      "workflow_version_id" = excluded."workflow_version_id",
      "updated_at" = now();
  end if;
  v_graph := "better_supabase"."lifecycle_graph"(v_version);
  if not coalesce((v_graph -> 'transitions' -> old."status"::text) ? new."status"::text, false) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  select "pause_expires_at", "paused_at" is not null into v_until, v_paused from "better_supabase"."subject_lifecycles" where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
  if coalesce(v_paused, false) then
    if v_until is null or v_until > now() then
      raise exception 'the record is paused; resume it first' using errcode = '55000', hint = 'STATE_PAUSED';
    end if;
    update "better_supabase"."subject_lifecycles" set "paused_at" = null, "pause_expires_at" = null, "pause_reason" = null, "paused_by" = null, "updated_at" = now()
    where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
    perform "better_supabase".emit_event('change_request.status_resumed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."organization_id", 'change_request', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('change_request.status_changed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$$;

create trigger bsb_transition_change_request
  before insert or update of "status" on "public"."change_requests"
  for each row
  execute function better_supabase.bsb_transition_change_request();

create or replace function better_supabase.bsb_transition_drive_node()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'INSERT' then
    
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."document_status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'drive_node', new."id"::text, null::text, new."document_status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."document_status" is not distinct from old."document_status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if new."document_status" is null or not (old."document_status" is null and new."document_status"::text = 'draft') and not (case old."document_status"::text when 'draft' then new."document_status"::text = any ('{in_review}'::text[]) when 'in_review' then new."document_status"::text = any ('{draft,effective}'::text[]) when 'effective' then new."document_status"::text = any ('{obsolete}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  -- The approvals module sets better_supabase.approval to the request it
  -- just approved before it makes the transition.
  if (case old."document_status"::text when 'in_review' then new."document_status"::text = any ('{effective}'::text[]) else false end)
    and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    and not exists (
      select 1 from "better_supabase"."approval_requests" a
      where a."id"::text = nullif(current_setting('better_supabase.approval', true), '')
        and a."status" = 'approved'
        and a."subject_type" = 'drive_node'
        and a."subject_id" = new."id"::text
    ) then
    raise exception 'that status change needs an approved request' using errcode = '42501', hint = 'STATE_APPROVAL_REQUIRED';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'drive_node', new."id"::text, old."document_status"::text, new."document_status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('drive_node.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'drive_node', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."document_status"::text, 'to', new."document_status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/drive_node/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$$;

create or replace function better_supabase.bsb_insert_status_drive_node()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if current_user::text = any (array['anon', 'authenticated'])
    and new."document_status"::text not in ('draft', 'in_review')
    and not (better_supabase.import_run() is not null) then
    raise exception 'a new record can''t start in that status' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  return new;
end;
$$;

revoke execute
  on function better_supabase.bsb_insert_status_drive_node()
  from public, anon, authenticated;

create trigger bsb_transition_drive_node
  before insert or update of "document_status" on "better_supabase"."drive_nodes"
  for each row
  execute function better_supabase.bsb_transition_drive_node();

create trigger bsb_insert_status_drive_node
  before insert on "better_supabase"."drive_nodes"
  for each row
  execute function better_supabase.bsb_insert_status_drive_node();

create or replace function better_supabase.bsb_transition_warranty_claim()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'INSERT' then
    if new."status" is null then
      new."status" := 'draft';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'warranty_claim', new."id"::text, null::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."status"::text when 'draft' then new."status"::text = any ('{submitted}'::text[]) when 'submitted' then new."status"::text = any ('{approved,denied}'::text[]) when 'approved' then new."status"::text = any ('{closed}'::text[]) when 'denied' then new."status"::text = any ('{closed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'warranty_claim', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('warranty_claim.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'warranty_claim', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/warranty_claim/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$$;

create or replace function better_supabase.bsb_insert_status_warranty_claim()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if current_user::text = any (array['anon', 'authenticated'])
    and new."status"::text not in ('draft', 'submitted')
    and not (better_supabase.import_run() is not null) then
    raise exception 'a new record can''t start in that status' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  return new;
end;
$$;

revoke execute
  on function better_supabase.bsb_insert_status_warranty_claim()
  from public, anon, authenticated;

create or replace function better_supabase.bsb_transition_subscription()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'INSERT' then
    if new."status" is null then
      new."status" := 'draft';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'subscription', new."id"::text, null::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."status"::text when 'draft' then new."status"::text = any ('{active,closed}'::text[]) when 'active' then new."status"::text = any ('{paused,closed}'::text[]) when 'paused' then new."status"::text = any ('{active,closed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'subscription', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('subscription.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'subscription', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', case old."status"::text || '>' || new."status"::text when 'draft>active' then 'activate' when 'active>paused' then 'pause' when 'paused>active' then 'resume' when 'draft>closed' then 'close' when 'active>closed' then 'close' when 'paused>closed' then 'close' end, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/subscription/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$$;

create or replace function better_supabase.bsb_insert_status_subscription()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if current_user::text = any (array['anon', 'authenticated'])
    and new."status"::text not in ('draft', 'active', 'closed')
    and not (better_supabase.import_run() is not null) then
    raise exception 'a new record can''t start in that status' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  return new;
end;
$$;

revoke execute
  on function better_supabase.bsb_insert_status_subscription()
  from public, anon, authenticated;

-- Sets the status as the caller, so the subject table's policies decide
-- whether they may update the record; the trigger checks the edge. actor
-- carries the name, email, ip and userAgent the history row keeps, e.g. for
-- a portal visitor who isn't an auth user, and the id of the user the
-- service role acts for.
create or replace function "better_supabase"."transition" (
  subject_type text,
  subject_id   text,
  to_status    text,
  reason       text  default null,
  actor        jsonb default null
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
begin
  perform set_config('better_supabase.transition_reason', coalesce(transition.reason, ''), true);
  if transition.actor is not null then
    if jsonb_typeof(transition.actor) <> 'object' then
      raise exception 'actor must be an object of id, name, email, ip and userAgent' using errcode = '22023', hint = 'STATE_ACTOR_INVALID';
    end if;
    begin
      perform nullif(transition.actor ->> 'ip', '')::inet, nullif(transition.actor ->> 'id', '')::uuid;
    exception when invalid_text_representation then
      raise exception 'actor.ip must be an IP address and actor.id a user id' using errcode = '22023', hint = 'STATE_ACTOR_INVALID';
    end;
  end if;
  perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(transition.actor::text, '') else coalesce(nullif(transition.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_status_transition"(text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::text, $2::text, $3::text)', v_hook::oid::regproc)
        using transition.subject_type, transition.subject_id, transition.to_status;
    end if;
  end;
  case transition.subject_type
    when 'work_item' then
      update "better_supabase"."work_items" s set "state" = better_supabase.as_column_type(transition.to_status, (null::"better_supabase"."work_items")."state")
      where s."id" = (transition.subject_id)::uuid;
    when 'change_request' then
      update "public"."change_requests" s set "status" = better_supabase.as_column_type(transition.to_status, (null::"public"."change_requests")."status")
      where s."id" = (transition.subject_id)::uuid;
    when 'drive_node' then
      update "better_supabase"."drive_nodes" s set "document_status" = better_supabase.as_column_type(transition.to_status, (null::"better_supabase"."drive_nodes")."document_status")
      where s."id" = (transition.subject_id)::uuid;
    when 'warranty_claim' then
      update "better_supabase"."warranty_claims" s set "status" = better_supabase.as_column_type(transition.to_status, (null::"better_supabase"."warranty_claims")."status")
      where s."id" = (transition.subject_id)::uuid;
    when 'subscription' then
      update "better_supabase"."subscriptions" s set "status" = better_supabase.as_column_type(transition.to_status, (null::"better_supabase"."subscriptions")."status")
      where s."id" = (transition.subject_id)::uuid;
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
  v_found := found;
  perform set_config('better_supabase.transition_reason', '', true);
  perform set_config('better_supabase.transition_actor', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_status_transition"(text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::text, $2::text)', v_hook::oid::regproc)
        using transition.subject_type, transition.to_status;
    end if;
  end;
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."transition"(text, text, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."transition"(text, text, text, text, jsonb)
  to authenticated, service_role;

create table "better_supabase"."status_action_requests" (
  tenant_id       text        not null,
  subject_type    text        not null,
  subject_id      text        not null,
  action          text        not null,
  idempotency_key text        not null,
  result          jsonb       not null,
  created_at      timestamptz not null default now(),
  primary key (tenant_id, idempotency_key)
);

alter table "better_supabase"."status_action_requests"
  enable row level security;

grant select, delete on "better_supabase"."status_action_requests" to service_role;

-- Runs one named machine action with idempotency, expected status and lock handling.

create or replace function "better_supabase"."run_action" (
  subject_type     text,
  subject_id       text,
  action           text,
  input            jsonb       default '{}'::jsonb,
  idempotency_key  text        default null,
  expected_version timestamptz default null,
  expected_status  text        default null,
  reason           text        default null
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_from text;
  v_to text;
  v_tenant text;
  v_result jsonb;
  v_cached jsonb;
  v_out jsonb;
begin
  case run_action.subject_type
    when 'work_item' then
      select s."state"::text, s."tenant_id"::text
      into v_from, v_tenant
      from "better_supabase"."work_items" s
      where s."id" = (run_action.subject_id)::uuid;
      if not found then
        raise exception 'subject was not found' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        raise exception 'record status changed since it was read' using errcode = 'BS409', hint = 'STATE_STATUS_UNEXPECTED';
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from "better_supabase"."status_action_requests" r
        where r.tenant_id = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
      raise exception 'unknown action for this machine' using errcode = '22023', hint = 'STATE_ACTION_UNKNOWN';
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into "better_supabase"."status_action_requests" (tenant_id, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (tenant_id, idempotency_key) do nothing;
      end if;
      return v_out;
    when 'change_request' then
      select s."status"::text, s."organization_id"::text
      into v_from, v_tenant
      from "public"."change_requests" s
      where s."id" = (run_action.subject_id)::uuid;
      if not found then
        raise exception 'subject was not found' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        raise exception 'record status changed since it was read' using errcode = 'BS409', hint = 'STATE_STATUS_UNEXPECTED';
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from "better_supabase"."status_action_requests" r
        where r.tenant_id = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
      raise exception 'unknown action for this machine' using errcode = '22023', hint = 'STATE_ACTION_UNKNOWN';
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into "better_supabase"."status_action_requests" (tenant_id, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (tenant_id, idempotency_key) do nothing;
      end if;
      return v_out;
    when 'drive_node' then
      select s."document_status"::text, s."tenant_id"::text
      into v_from, v_tenant
      from "better_supabase"."drive_nodes" s
      where s."id" = (run_action.subject_id)::uuid;
      if not found then
        raise exception 'subject was not found' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        raise exception 'record status changed since it was read' using errcode = 'BS409', hint = 'STATE_STATUS_UNEXPECTED';
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from "better_supabase"."status_action_requests" r
        where r.tenant_id = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
      raise exception 'unknown action for this machine' using errcode = '22023', hint = 'STATE_ACTION_UNKNOWN';
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into "better_supabase"."status_action_requests" (tenant_id, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (tenant_id, idempotency_key) do nothing;
      end if;
      return v_out;
    when 'warranty_claim' then
      select s."status"::text, s."tenant_id"::text
      into v_from, v_tenant
      from "better_supabase"."warranty_claims" s
      where s."id" = (run_action.subject_id)::uuid;
      if not found then
        raise exception 'subject was not found' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        raise exception 'record status changed since it was read' using errcode = 'BS409', hint = 'STATE_STATUS_UNEXPECTED';
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from "better_supabase"."status_action_requests" r
        where r.tenant_id = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
      raise exception 'unknown action for this machine' using errcode = '22023', hint = 'STATE_ACTION_UNKNOWN';
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into "better_supabase"."status_action_requests" (tenant_id, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (tenant_id, idempotency_key) do nothing;
      end if;
      return v_out;
    when 'subscription' then
      select s."status"::text, s."tenant_id"::text
      into v_from, v_tenant
      from "better_supabase"."subscriptions" s
      where s."id" = (run_action.subject_id)::uuid;
      if not found then
        raise exception 'subject was not found' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        raise exception 'record status changed since it was read' using errcode = 'BS409', hint = 'STATE_STATUS_UNEXPECTED';
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from "better_supabase"."status_action_requests" r
        where r.tenant_id = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
      raise exception 'unknown action for this machine' using errcode = '22023', hint = 'STATE_ACTION_UNKNOWN';
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into "better_supabase"."status_action_requests" (tenant_id, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (tenant_id, idempotency_key) do nothing;
      end if;
      return v_out;
  else
    raise exception 'unknown state machine' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
end;
$$;

revoke execute
  on function "better_supabase"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  to authenticated, service_role;

-- Pauses the record until a time (or until resume_lifecycle when null); the
-- trigger refuses transitions meanwhile (STATE_PAUSED). As the caller.
create or replace function "better_supabase"."pause_lifecycle" (
  subject_type text,
  subject_id   text,
  until        timestamptz,
  reason       text
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', pause_lifecycle.subject_type, 'id', pause_lifecycle.subject_id, 'op', 'pause', 'until', pause_lifecycle.until, 'reason', pause_lifecycle.reason))::text, true);
  case pause_lifecycle.subject_type
    when 'work_item' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'change_request' then
      update "public"."change_requests" s set "status" = s."status"
      where s."id" = (pause_lifecycle.subject_id)::uuid;
    when 'drive_node' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'warranty_claim' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'subscription' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute
  on function "better_supabase"."pause_lifecycle"(text, text, timestamptz, text)
  from public, anon;

grant execute
  on function "better_supabase"."pause_lifecycle"(text, text, timestamptz, text)
  to authenticated, service_role;

-- Ends a pause. Returns false when the record wasn't paused. As the caller.
create or replace function "better_supabase"."resume_lifecycle" (
  subject_type text,
  subject_id   text
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', resume_lifecycle.subject_type, 'id', resume_lifecycle.subject_id, 'op', 'resume'))::text, true);
  case resume_lifecycle.subject_type
    when 'work_item' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'change_request' then
      update "public"."change_requests" s set "status" = s."status"
      where s."id" = (resume_lifecycle.subject_id)::uuid;
    when 'drive_node' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'warranty_claim' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'subscription' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute on function "better_supabase"."resume_lifecycle"(text, text) from public, anon;

grant execute
  on function "better_supabase"."resume_lifecycle"(text, text)
  to authenticated, service_role;

-- Turns one of options.machines.<name>.flags on or off. Returns false when
-- the flag already had that value. As the caller.
create or replace function "better_supabase"."set_lifecycle_flag" (
  subject_type text,
  subject_id   text,
  flag         text,
  enabled      boolean
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_found boolean;
  v_changed boolean;
begin
  perform set_config('better_supabase.lifecycle_changed', '', true);
  perform set_config('better_supabase.lifecycle_op', (jsonb_build_object('machine', set_lifecycle_flag.subject_type, 'id', set_lifecycle_flag.subject_id, 'op', 'flag', 'flag', set_lifecycle_flag.flag, 'enabled', coalesce(set_lifecycle_flag.enabled, false)))::text, true);
  case set_lifecycle_flag.subject_type
    when 'work_item' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'change_request' then
      update "public"."change_requests" s set "status" = s."status"
      where s."id" = (set_lifecycle_flag.subject_id)::uuid;
    when 'drive_node' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'warranty_claim' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    when 'subscription' then
      raise exception 'the machine has no lifecycle; set lifecycle: true' using errcode = '22023', hint = 'STATE_LIFECYCLE_DISABLED';
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
  v_found := found;
  v_changed := current_setting('better_supabase.lifecycle_changed', true) = '1';
  perform set_config('better_supabase.lifecycle_op', '', true);
  perform set_config('better_supabase.lifecycle_changed', '', true);
  if not v_found then
    raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
  end if;
  return v_changed;
end;
$$;

revoke execute
  on function "better_supabase"."set_lifecycle_flag"(text, text, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."set_lifecycle_flag"(text, text, text, boolean)
  to authenticated, service_role;

-- The record's status, progress through options.machines.<name>.order and,
-- with lifecycle: true, its flags, pause and pinned version. It runs as the
-- caller: a record they can't see is STATE_SUBJECT_NOT_FOUND.
create or replace function "better_supabase"."status_state" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_status text;
  v_tenant text;
  v_step integer;
  v_paused boolean := false;
  v_next text[];
  v_life "better_supabase"."subject_lifecycles"%rowtype;
  v_order text[];
begin
  case status_state.subject_type
    when 'work_item' then
      select s."state"::text, s."tenant_id"::text into v_status, v_tenant
      from "better_supabase"."work_items" s where s."id" = (status_state.subject_id)::uuid;
      if not found then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;

      v_next := case v_status when 'triage' then '{backlog,unstarted,started,completed,canceled}'::text[] when 'backlog' then '{triage,unstarted,started,completed,canceled}'::text[] when 'unstarted' then '{triage,backlog,started,completed,canceled}'::text[] when 'started' then '{triage,backlog,unstarted,completed,canceled}'::text[] when 'completed' then '{triage,backlog,unstarted,started,canceled}'::text[] when 'canceled' then '{triage,backlog,unstarted,started,completed}'::text[] else '{}'::text[] end;
      v_step := array_position('{triage,backlog,unstarted,started,completed}'::text[], v_status);
      return jsonb_build_object(
        'organizationId', v_tenant, 'subjectType', 'work_item', 'subjectId', status_state.subject_id,
        'status', v_status, 'next', to_jsonb(v_next), 'actions', jsonb_build_array(jsonb_build_object('name', 'backlog', 'to', 'backlog', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'unstarted', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'unstarted', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'unstarted', 'to', 'unstarted', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'started', 'to', 'started', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'completed', 'to', 'completed', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'started', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'started', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'canceled', 'to', 'canceled', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'started', 'completed']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['triage', 'backlog', 'unstarted', 'started', 'completed']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'triage', 'to', 'triage', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['backlog', 'unstarted', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['backlog', 'unstarted', 'started', 'completed', 'canceled']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null)), 'order', to_jsonb('{triage,backlog,unstarted,started,completed}'::text[]), 'step', v_step, 'steps', 5, 'progress', case when v_step is null then null when 5 = 1 then 1 else round((v_step - 1)::numeric / 4, 4) end,
        'version', null, 'flags', '[]'::jsonb, 'paused', false, 'pausedAt', null, 'pausedUntil', null, 'pauseReason', null);
    when 'change_request' then
      select s."status"::text, s."organization_id"::text into v_status, v_tenant
      from "public"."change_requests" s where s."id" = (status_state.subject_id)::uuid;
      if not found then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      select * into v_life from "better_supabase"."subject_lifecycles" x
      where x."subject_type" = 'change_request' and x."subject_id" = status_state.subject_id;
      v_paused := v_life."paused_at" is not null and (v_life."pause_expires_at" is null or v_life."pause_expires_at" > now());
      v_order := coalesce(array(select jsonb_array_elements_text("better_supabase"."lifecycle_graph"(v_life."workflow_version_id") -> 'order')), '{}'::text[]);
      v_next := coalesce(array(select jsonb_array_elements_text("better_supabase"."lifecycle_graph"(v_life."workflow_version_id") -> 'transitions' -> v_status)), '{}'::text[]);
      if v_paused then
        v_next := '{}'::text[];
      end if;
      v_step := array_position(v_order, v_status);
      return jsonb_build_object(
        'organizationId', v_tenant, 'subjectType', 'change_request', 'subjectId', status_state.subject_id,
        'status', v_status, 'next', to_jsonb(v_next), 'actions', '[]'::jsonb, 'order', to_jsonb(v_order), 'step', v_step, 'steps', nullif(cardinality(v_order), 0), 'progress', case when v_step is null then null when cardinality(v_order) = 1 then 1 else round((v_step - 1)::numeric / (cardinality(v_order) - 1), 4) end,
        'version', v_life."version", 'flags', to_jsonb(coalesce(v_life."flags", '{}')),
        'paused', v_paused, 'pausedAt', case when v_paused then v_life."paused_at" end,
        'pausedUntil', case when v_paused then v_life."pause_expires_at" end,
        'pauseReason', case when v_paused then v_life."pause_reason" end, 'workflow', 'change-requests', 'workflowVersionId', v_life."workflow_version_id");
    when 'drive_node' then
      select s."document_status"::text, s."tenant_id"::text into v_status, v_tenant
      from "better_supabase"."drive_nodes" s where s."id" = (status_state.subject_id)::uuid;
      if not found then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;

      v_next := case when v_status is null then '{draft}'::text[] else case v_status when 'draft' then '{in_review}'::text[] when 'in_review' then '{draft,effective}'::text[] when 'effective' then '{obsolete}'::text[] else '{}'::text[] end end;
      v_step := array_position(null::text[], v_status);
      return jsonb_build_object(
        'organizationId', v_tenant, 'subjectType', 'drive_node', 'subjectId', status_state.subject_id,
        'status', v_status, 'next', to_jsonb(v_next), 'actions', jsonb_build_array(jsonb_build_object('name', 'in_review', 'to', 'in_review', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'draft', 'to', 'draft', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['in_review']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['in_review']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'effective', 'to', 'effective', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['in_review']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['in_review']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', true, 'risk', null), jsonb_build_object('name', 'obsolete', 'to', 'obsolete', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['effective']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['effective']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null)), 'order', to_jsonb(null::text[]), 'step', v_step, 'steps', null, 'progress', null,
        'version', null, 'flags', '[]'::jsonb, 'paused', false, 'pausedAt', null, 'pausedUntil', null, 'pauseReason', null);
    when 'warranty_claim' then
      select s."status"::text, s."tenant_id"::text into v_status, v_tenant
      from "better_supabase"."warranty_claims" s where s."id" = (status_state.subject_id)::uuid;
      if not found then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;

      v_next := case v_status when 'draft' then '{submitted}'::text[] when 'submitted' then '{approved,denied}'::text[] when 'approved' then '{closed}'::text[] when 'denied' then '{closed}'::text[] else '{}'::text[] end;
      v_step := array_position(null::text[], v_status);
      return jsonb_build_object(
        'organizationId', v_tenant, 'subjectType', 'warranty_claim', 'subjectId', status_state.subject_id,
        'status', v_status, 'next', to_jsonb(v_next), 'actions', jsonb_build_array(jsonb_build_object('name', 'submitted', 'to', 'submitted', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'approved', 'to', 'approved', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['submitted']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['submitted']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'denied', 'to', 'denied', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['submitted']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['submitted']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'closed', 'to', 'closed', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['approved', 'denied']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['approved', 'denied']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null)), 'order', to_jsonb(null::text[]), 'step', v_step, 'steps', null, 'progress', null,
        'version', null, 'flags', '[]'::jsonb, 'paused', false, 'pausedAt', null, 'pausedUntil', null, 'pauseReason', null);
    when 'subscription' then
      select s."status"::text, s."tenant_id"::text into v_status, v_tenant
      from "better_supabase"."subscriptions" s where s."id" = (status_state.subject_id)::uuid;
      if not found then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;

      v_next := case v_status when 'draft' then '{active,closed}'::text[] when 'active' then '{paused,closed}'::text[] when 'paused' then '{active,closed}'::text[] else '{}'::text[] end;
      v_step := array_position(null::text[], v_status);
      return jsonb_build_object(
        'organizationId', v_tenant, 'subjectType', 'subscription', 'subjectId', status_state.subject_id,
        'status', v_status, 'next', to_jsonb(v_next), 'actions', jsonb_build_array(jsonb_build_object('name', 'active', 'to', 'active', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft', 'paused']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft', 'paused']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'closed', 'to', 'closed', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft', 'active', 'paused']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['draft', 'active', 'paused']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null), jsonb_build_object('name', 'paused', 'to', 'paused', 'available', (case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['active']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end is null), 'blocked', case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(array['active']::text[])) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status') else null end, 'requiresApproval', false, 'risk', null)), 'order', to_jsonb(null::text[]), 'step', v_step, 'steps', null, 'progress', null,
        'version', null, 'flags', '[]'::jsonb, 'paused', false, 'pausedAt', null, 'pausedUntil', null, 'pauseReason', null);
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
end;
$$;

revoke execute on function "better_supabase"."status_state"(text, text) from public, anon;

grant execute
  on function "better_supabase"."status_state"(text, text)
  to authenticated, service_role;

-- Batched status_state for up to 200 ids of one subject_type, as the caller.
create or replace function "better_supabase"."status_states" (
  subject_type text,
  subject_ids  text[]
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(
    jsonb_object_agg(
      id,
      "better_supabase"."status_state"(status_states.subject_type, id)
    ),
    '{}'::jsonb
  )
  from unnest(coalesce(status_states.subject_ids[1:200], '{}'::text[])) as id;
$$;

revoke execute on function "better_supabase"."status_states"(text, text[]) from public, anon;

grant execute
  on function "better_supabase"."status_states"(text, text[])
  to authenticated, service_role;

-- The record's status changes, newest first, as the caller. before and
-- before_id (the last change's createdAt and id) page back; changes that
-- share a time order by id as text in byte order, which is uuid order.

create or replace function "better_supabase"."list_status_history" (
  subject_type text,
  subject_id   text,
  before       timestamptz default null,
  before_id    text        default null,
  max_rows     integer     default 50
)
  returns jsonb
  language plpgsql
  volatile
  security invoker
  set search_path = ''
  as $$
begin
  if list_status_history.subject_type in ('usage_lease', 'purchase_order', 'purchase_requisition', 'transfer', 'stock_count', 'order', 'fulfillment', 'order_payment', 'order_refund', 'return', 'cart', 'quote', 'invoice', 'application', 'job_opening', 'employee', 'billing_charge', 'hours_approval', 'work_order', 'dispatch_booking', 'shipment', 'contract', 'contract_obligation', 'shift', 'shift_assignment', 'shift_swap', 'accounting_entry', 'payment_batch', 'payment_batch_item', 'bank_transaction', 'payroll_run', 'rfq', 'rfq_quote', 'rfq_supplier', 'time_rule_run', 'payment', 'payment_refund', 'payment_dispute', 'payment_mandate', 'payment_payout', 'credit_grant') then
      if not better_supabase.bsb_record_visible(case list_status_history.subject_type when 'usage_lease' then '"better_supabase"."usage_leases"' when 'purchase_order' then '"better_supabase"."purchase_orders"' when 'purchase_requisition' then '"better_supabase"."purchase_requisitions"' when 'transfer' then '"better_supabase"."stock_transfers"' when 'stock_count' then '"better_supabase"."stock_counts"' when 'order' then '"better_supabase"."orders"' when 'fulfillment' then '"better_supabase"."order_fulfillments"' when 'order_payment' then '"better_supabase"."order_payments"' when 'order_refund' then '"better_supabase"."order_refunds"' when 'return' then '"better_supabase"."order_returns"' when 'cart' then '"better_supabase"."carts"' when 'quote' then '"better_supabase"."quotes"' when 'invoice' then '"better_supabase"."invoices"' when 'application' then '"better_supabase"."applications"' when 'job_opening' then '"better_supabase"."job_openings"' when 'employee' then '"better_supabase"."employees"' when 'billing_charge' then '"better_supabase"."billing_charges"' when 'hours_approval' then '"better_supabase"."hours_approvals"' when 'work_order' then '"better_supabase"."work_orders"' when 'dispatch_booking' then '"better_supabase"."dispatch_bookings"' when 'shipment' then '"better_supabase"."shipments"' when 'contract' then '"better_supabase"."contracts"' when 'contract_obligation' then '"better_supabase"."contract_obligations"' when 'shift' then '"better_supabase"."shifts"' when 'shift_assignment' then '"better_supabase"."shift_assignments"' when 'shift_swap' then '"better_supabase"."shift_swaps"' when 'accounting_entry' then '"better_supabase"."accounting_entries"' when 'payment_batch' then '"better_supabase"."payment_batches"' when 'payment_batch_item' then '"better_supabase"."payment_batch_items"' when 'bank_transaction' then '"better_supabase"."bank_transactions"' when 'payroll_run' then '"better_supabase"."payroll_runs"' when 'rfq' then '"better_supabase"."rfqs"' when 'rfq_quote' then '"better_supabase"."rfq_quotes"' when 'rfq_supplier' then '"better_supabase"."rfq_suppliers"' when 'time_rule_run' then '"better_supabase"."time_rule_runs"' when 'payment' then '"better_supabase"."payments"' when 'payment_refund' then '"better_supabase"."payment_refunds"' when 'payment_dispute' then '"better_supabase"."payment_disputes"' when 'payment_mandate' then '"better_supabase"."payment_mandates"' when 'payment_payout' then '"better_supabase"."payment_payouts"' when 'credit_grant' then '"better_supabase"."credit_grants"' end, case list_status_history.subject_type when 'usage_lease' then 'id' when 'purchase_order' then 'id' when 'purchase_requisition' then 'id' when 'transfer' then 'id' when 'stock_count' then 'id' when 'order' then 'id' when 'fulfillment' then 'id' when 'order_payment' then 'id' when 'order_refund' then 'id' when 'return' then 'id' when 'cart' then 'id' when 'quote' then 'id' when 'invoice' then 'id' when 'application' then 'id' when 'job_opening' then 'id' when 'employee' then 'id' when 'billing_charge' then 'id' when 'hours_approval' then 'id' when 'work_order' then 'id' when 'dispatch_booking' then 'id' when 'shipment' then 'id' when 'contract' then 'id' when 'contract_obligation' then 'id' when 'shift' then 'id' when 'shift_assignment' then 'id' when 'shift_swap' then 'id' when 'accounting_entry' then 'id' when 'payment_batch' then 'id' when 'payment_batch_item' then 'id' when 'bank_transaction' then 'id' when 'payroll_run' then 'id' when 'rfq' then 'id' when 'rfq_quote' then 'id' when 'rfq_supplier' then 'id' when 'time_rule_run' then 'id' when 'payment' then 'id' when 'payment_refund' then 'id' when 'payment_dispute' then 'id' when 'payment_mandate' then 'id' when 'payment_payout' then 'id' when 'credit_grant' then 'id' end, list_status_history.subject_id) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = list_status_history.subject_type
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
  end if;
  case list_status_history.subject_type
    when 'work_item' then
      if not exists (select 1 from "better_supabase"."work_items" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'work_item'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'change_request' then
      if not exists (select 1 from "public"."change_requests" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'change_request'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'drive_node' then
      if not exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'drive_node'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'warranty_claim' then
      if not exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'warranty_claim'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'subscription' then
      if not exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'subscription'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
end;
$$;

revoke execute
  on function "better_supabase"."list_status_history"(text, text, timestamptz, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_status_history"(text, text, timestamptz, text, integer)
  to authenticated, service_role;

-- The record's stages timeline in display order, as the caller; empty for a
-- machine without stages: true.
create or replace function "better_supabase"."list_status_stages" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  case list_status_stages.subject_type
    when 'work_item' then
      if not exists (select 1 from "better_supabase"."work_items" s where s."id" = (list_status_stages.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      return '[]'::jsonb;
    when 'change_request' then
      if not exists (select 1 from "public"."change_requests" s where s."id" = (list_status_stages.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      return '[]'::jsonb;
    when 'drive_node' then
      if not exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (list_status_stages.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      return '[]'::jsonb;
    when 'warranty_claim' then
      if not exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (list_status_stages.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      return '[]'::jsonb;
    when 'subscription' then
      if not exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (list_status_stages.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      return '[]'::jsonb;
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
end;
$$;

revoke execute on function "better_supabase"."list_status_stages"(text, text) from public, anon;

grant execute
  on function "better_supabase"."list_status_stages"(text, text)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."status_history"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (case "better_supabase"."status_history"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'usage_lease' then
        better_supabase.bsb_record_visible('"better_supabase"."usage_leases"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'purchase_order' then
        better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'purchase_requisition' then
        better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'transfer' then
        better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'stock_count' then
        better_supabase.bsb_record_visible('"better_supabase"."stock_counts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order' then
        better_supabase.bsb_record_visible('"better_supabase"."orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'fulfillment' then
        better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order_payment' then
        better_supabase.bsb_record_visible('"better_supabase"."order_payments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'order_refund' then
        better_supabase.bsb_record_visible('"better_supabase"."order_refunds"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'return' then
        better_supabase.bsb_record_visible('"better_supabase"."order_returns"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'cart' then
        better_supabase.bsb_record_visible('"better_supabase"."carts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'quote' then
        better_supabase.bsb_record_visible('"better_supabase"."quotes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'invoice' then
        better_supabase.bsb_record_visible('"better_supabase"."invoices"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'application' then
        better_supabase.bsb_record_visible('"better_supabase"."applications"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'job_opening' then
        better_supabase.bsb_record_visible('"better_supabase"."job_openings"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'employee' then
        better_supabase.bsb_record_visible('"better_supabase"."employees"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'billing_charge' then
        better_supabase.bsb_record_visible('"better_supabase"."billing_charges"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'hours_approval' then
        better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'work_order' then
        better_supabase.bsb_record_visible('"better_supabase"."work_orders"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'dispatch_booking' then
        better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shipment' then
        better_supabase.bsb_record_visible('"better_supabase"."shipments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'contract' then
        better_supabase.bsb_record_visible('"better_supabase"."contracts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'contract_obligation' then
        better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift' then
        better_supabase.bsb_record_visible('"better_supabase"."shifts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift_assignment' then
        better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'shift_swap' then
        better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'accounting_entry' then
        better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_batch' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_batches"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_batch_item' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'bank_transaction' then
        better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payroll_run' then
        better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq' then
        better_supabase.bsb_record_visible('"better_supabase"."rfqs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq_quote' then
        better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'rfq_supplier' then
        better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'time_rule_run' then
        better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment' then
        better_supabase.bsb_record_visible('"better_supabase"."payments"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_refund' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_dispute' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_mandate' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'payment_payout' then
        better_supabase.bsb_record_visible('"better_supabase"."payment_payouts"', 'id',
        "better_supabase"."status_history"."subject_id")
      when 'credit_grant' then
        better_supabase.bsb_record_visible('"better_supabase"."credit_grants"', 'id',
        "better_supabase"."status_history"."subject_id")
      else false
    end)
  );

create policy bsb_tenant_scope_insert on "better_supabase"."status_history"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."status_history"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."status_history"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."status_stages"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (case "better_supabase"."status_stages"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."status_stages"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."status_stages"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."status_stages"."subject_id")
      else false
    end)
  );

create policy bsb_tenant_scope_insert on "better_supabase"."status_stages"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."status_stages"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."status_stages"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."subject_lifecycles"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (case "better_supabase"."subject_lifecycles"."subject_type"
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'change_request' then exists (select 1 from "public"."change_requests" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s
        where s."id" = ("better_supabase"."subject_lifecycles"."subject_id")::uuid)
      when 'warranty_claim' then
        better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"', 'id',
        "better_supabase"."subject_lifecycles"."subject_id")
      when 'subscription' then
        better_supabase.bsb_record_visible('"better_supabase"."subscriptions"', 'id',
        "better_supabase"."subject_lifecycles"."subject_id")
      else false
    end)
  );

create policy bsb_tenant_scope_insert on "better_supabase"."subject_lifecycles"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."subject_lifecycles"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."subject_lifecycles"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "status_history_tenant_idx" on "better_supabase"."status_history" ("tenant_id");

create index "status_stages_tenant_idx" on "better_supabase"."status_stages" ("tenant_id");

create index "subject_lifecycles_tenant_idx" on "better_supabase"."subject_lifecycles" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."subject_lifecycles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What state-machine declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_state_machine"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"state-machine","level":3,"tables":[
  {"name":"better_supabase.status_history","table":"\"better_supabase\".\"status_history\"","user":"actor_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_stages","table":"\"better_supabase\".\"status_stages\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.subject_lifecycles","table":"\"better_supabase\".\"subject_lifecycles\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_action_requests","table":"\"better_supabase\".\"status_action_requests\"","tenant":"tenant_id","export":false}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_state_machine"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_state_machine"() to service_role;

-- blocks.state-machine.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."bsb_record_visible" (
  p_table  text,
  p_column text,
  p_id     text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."bsb_record_visible"($1, $2, $3) $$;

revoke execute on function "api"."bsb_record_visible"(text, text, text) from public, anon;

grant execute
  on function "api"."bsb_record_visible"(text, text, text)
  to authenticated, service_role;

create or replace function "api"."transition" (
  subject_type text,
  subject_id   text,
  to_status    text,
  reason       text  default null,
  actor        jsonb default null
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."transition"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."transition"(text, text, text, text, jsonb) from public, anon;

grant execute
  on function "api"."transition"(text, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."run_action" (
  subject_type     text,
  subject_id       text,
  action           text,
  input            jsonb       default '{}'::jsonb,
  idempotency_key  text        default null,
  expected_version timestamptz default null,
  expected_status  text        default null,
  reason           text        default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."run_action"($1, $2, $3, $4, $5, $6, $7, $8) $$;

revoke execute
  on function "api"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  from public, anon;

grant execute
  on function "api"."run_action"(text, text, text, jsonb, text, timestamptz, text, text)
  to authenticated, service_role;

create or replace function "api"."pause_lifecycle" (
  subject_type text,
  subject_id   text,
  until        timestamptz,
  reason       text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."pause_lifecycle"($1, $2, $3, $4) $$;

revoke execute on function "api"."pause_lifecycle"(text, text, timestamptz, text) from public, anon;

grant execute
  on function "api"."pause_lifecycle"(text, text, timestamptz, text)
  to authenticated, service_role;

create or replace function "api"."resume_lifecycle" (
  subject_type text,
  subject_id   text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."resume_lifecycle"($1, $2) $$;

revoke execute on function "api"."resume_lifecycle"(text, text) from public, anon;

grant execute on function "api"."resume_lifecycle"(text, text) to authenticated, service_role;

create or replace function "api"."set_lifecycle_flag" (
  subject_type text,
  subject_id   text,
  flag         text,
  enabled      boolean
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_lifecycle_flag"($1, $2, $3, $4) $$;

revoke execute on function "api"."set_lifecycle_flag"(text, text, text, boolean) from public, anon;

grant execute
  on function "api"."set_lifecycle_flag"(text, text, text, boolean)
  to authenticated, service_role;

create or replace function "api"."status_state" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."status_state"($1, $2) $$;

revoke execute on function "api"."status_state"(text, text) from public, anon;

grant execute on function "api"."status_state"(text, text) to authenticated, service_role;

create or replace function "api"."status_states" (
  subject_type text,
  subject_ids  text[]
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."status_states"($1, $2) $$;

revoke execute on function "api"."status_states"(text, text[]) from public, anon;

grant execute on function "api"."status_states"(text, text[]) to authenticated, service_role;

create or replace function "api"."list_status_history" (
  subject_type text,
  subject_id   text,
  before       timestamptz default null,
  before_id    text        default null,
  max_rows     integer     default 50
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_status_history"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."list_status_history"(text, text, timestamptz, text, integer)
  from public, anon;

grant execute
  on function "api"."list_status_history"(text, text, timestamptz, text, integer)
  to authenticated, service_role;

create or replace function "api"."list_status_stages" (
  subject_type text,
  subject_id   text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_status_stages"($1, $2) $$;

revoke execute on function "api"."list_status_stages"(text, text) from public, anon;

grant execute on function "api"."list_status_stages"(text, text) to authenticated, service_role;
