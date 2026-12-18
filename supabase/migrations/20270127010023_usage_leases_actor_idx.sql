SET local check_function_bodies = off;

DROP POLICY "bsb_status_history_read" ON "better_supabase"."status_history";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."status_history";

CREATE OR REPLACE FUNCTION better_supabase.guard_usage_lease_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'open>settled' then 'settle' when 'open>expired' then 'expire' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the usage lease can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_status_history (
  subject_type text,
  subject_id   text,
  before       timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  before_id    text                     DEFAULT NULL::text,
  max_rows     integer                  DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if list_status_history.subject_type in ('usage_lease', 'purchase_order', 'purchase_requisition', 'transfer', 'stock_count', 'order', 'fulfillment', 'order_payment', 'order_refund', 'return', 'cart', 'quote', 'invoice', 'application', 'job_opening', 'employee', 'billing_charge', 'hours_approval', 'work_order', 'dispatch_booking', 'shipment', 'contract', 'contract_obligation', 'shift', 'shift_assignment', 'shift_swap', 'accounting_entry', 'payment_batch', 'payment_batch_item', 'bank_transaction', 'payroll_run', 'rfq', 'rfq_quote', 'rfq_supplier', 'time_rule_run', 'payment', 'payment_refund', 'payment_dispute', 'payment_mandate', 'credit_grant') then
      if not better_supabase.bsb_record_visible(case list_status_history.subject_type when 'usage_lease' then '"better_supabase"."usage_leases"' when 'purchase_order' then '"better_supabase"."purchase_orders"' when 'purchase_requisition' then '"better_supabase"."purchase_requisitions"' when 'transfer' then '"better_supabase"."stock_transfers"' when 'stock_count' then '"better_supabase"."stock_counts"' when 'order' then '"better_supabase"."orders"' when 'fulfillment' then '"better_supabase"."order_fulfillments"' when 'order_payment' then '"better_supabase"."order_payments"' when 'order_refund' then '"better_supabase"."order_refunds"' when 'return' then '"better_supabase"."order_returns"' when 'cart' then '"better_supabase"."carts"' when 'quote' then '"better_supabase"."quotes"' when 'invoice' then '"better_supabase"."invoices"' when 'application' then '"better_supabase"."applications"' when 'job_opening' then '"better_supabase"."job_openings"' when 'employee' then '"better_supabase"."employees"' when 'billing_charge' then '"better_supabase"."billing_charges"' when 'hours_approval' then '"better_supabase"."hours_approvals"' when 'work_order' then '"better_supabase"."work_orders"' when 'dispatch_booking' then '"better_supabase"."dispatch_bookings"' when 'shipment' then '"better_supabase"."shipments"' when 'contract' then '"better_supabase"."contracts"' when 'contract_obligation' then '"better_supabase"."contract_obligations"' when 'shift' then '"better_supabase"."shifts"' when 'shift_assignment' then '"better_supabase"."shift_assignments"' when 'shift_swap' then '"better_supabase"."shift_swaps"' when 'accounting_entry' then '"better_supabase"."accounting_entries"' when 'payment_batch' then '"better_supabase"."payment_batches"' when 'payment_batch_item' then '"better_supabase"."payment_batch_items"' when 'bank_transaction' then '"better_supabase"."bank_transactions"' when 'payroll_run' then '"better_supabase"."payroll_runs"' when 'rfq' then '"better_supabase"."rfqs"' when 'rfq_quote' then '"better_supabase"."rfq_quotes"' when 'rfq_supplier' then '"better_supabase"."rfq_suppliers"' when 'time_rule_run' then '"better_supabase"."time_rule_runs"' when 'payment' then '"better_supabase"."payments"' when 'payment_refund' then '"better_supabase"."payment_refunds"' when 'payment_dispute' then '"better_supabase"."payment_disputes"' when 'payment_mandate' then '"better_supabase"."payment_mandates"' when 'credit_grant' then '"better_supabase"."credit_grants"' end, case list_status_history.subject_type when 'usage_lease' then 'id' when 'purchase_order' then 'id' when 'purchase_requisition' then 'id' when 'transfer' then 'id' when 'stock_count' then 'id' when 'order' then 'id' when 'fulfillment' then 'id' when 'order_payment' then 'id' when 'order_refund' then 'id' when 'return' then 'id' when 'cart' then 'id' when 'quote' then 'id' when 'invoice' then 'id' when 'application' then 'id' when 'job_opening' then 'id' when 'employee' then 'id' when 'billing_charge' then 'id' when 'hours_approval' then 'id' when 'work_order' then 'id' when 'dispatch_booking' then 'id' when 'shipment' then 'id' when 'contract' then 'id' when 'contract_obligation' then 'id' when 'shift' then 'id' when 'shift_assignment' then 'id' when 'shift_swap' then 'id' when 'accounting_entry' then 'id' when 'payment_batch' then 'id' when 'payment_batch_item' then 'id' when 'bank_transaction' then 'id' when 'payroll_run' then 'id' when 'rfq' then 'id' when 'rfq_quote' then 'id' when 'rfq_supplier' then 'id' when 'time_rule_run' then 'id' when 'payment' then 'id' when 'payment_refund' then 'id' when 'payment_dispute' then 'id' when 'payment_mandate' then 'id' when 'credit_grant' then 'id' end, list_status_history.subject_id) then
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_usage_lease_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('usage_lease.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'usage_lease', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'open>settled' then 'settle' when 'open>expired' then 'expire' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'usage-leases/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/usage');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'usage_lease', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.settle_usage_lease (
  lease_id        uuid,
  actual_quantity bigint DEFAULT NULL::bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."usage_leases"%rowtype;
  v_now timestamptz;
  v_charge bigint;
  v_status text;
  v_recorded jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the service role may settle usage leases' using errcode = '42501', hint = 'USAGE_FORBIDDEN';
  end if;
select * into v_row from "better_supabase"."usage_leases" x where x."id" = settle_usage_lease.lease_id for update;
  if not found then
    raise exception 'Usage lease not found' using errcode = 'P0002', hint = 'USAGE_LEASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    return jsonb_build_object(
      'id', v_row."id",
      'organization_id', v_row."tenant_id",
      'meter', v_row."meter",
      'idempotency_key', v_row."idempotency_key",
      'cap_quantity', v_row."cap_quantity",
      'status', v_row."status",
      'settled_quantity', v_row."settled_quantity",
      'started_at', v_row."started_at",
      'expires_at', v_row."expires_at",
      'settled_at', v_row."settled_at",
      'settled', false
    );
  end if;
  v_now := now();
  if v_now >= v_row."expires_at" then
    v_charge := v_row."cap_quantity";
    v_status := 'expired';
  else
    if settle_usage_lease.actual_quantity is null or settle_usage_lease.actual_quantity < 0 or settle_usage_lease.actual_quantity > v_row."cap_quantity" then
      raise exception 'actual_quantity must be between 0 and cap_quantity' using errcode = '22023', hint = 'USAGE_LEASE_QUANTITY';
    end if;
    v_charge := settle_usage_lease.actual_quantity;
    v_status := 'settled';
  end if;
  v_recorded := "better_supabase"."record_usage"(
    v_row."tenant_id",
    v_row."meter",
    v_charge,
    'lease:' || v_row."id"::text,
    v_row."source",
    v_row."metadata" || jsonb_build_object('lease_id', v_row."id", 'lease_status', v_status),
    v_row."actor_id"
  );
  update "better_supabase"."usage_leases" x set
    "status" = v_status,
    "settled_quantity" = v_charge,
    "settled_at" = v_now
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organization_id', v_row."tenant_id",
    'meter', v_row."meter",
    'idempotency_key', v_row."idempotency_key",
    'cap_quantity', v_row."cap_quantity",
    'status', v_row."status",
    'settled_quantity', v_row."settled_quantity",
    'started_at', v_row."started_at",
    'expires_at', v_row."expires_at",
    'settled_at', v_row."settled_at",
    'settled', true,
    'recorded', (v_recorded ->> 'recorded')::boolean,
    'used', v_recorded -> 'used',
    'today', v_recorded -> 'today'
  );
end;
$function$;

-- squawk-ignore require-concurrent-index-creation -- usage_leases is newly introduced in this branch and migrations run inside a transaction
CREATE INDEX usage_leases_actor_idx ON better_supabase.usage_leases USING btree (actor_id)
  WHERE (actor_id IS NOT NULL);

CREATE TRIGGER bsb_usage_lease_status_guard
  AFTER UPDATE ON better_supabase.usage_leases
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_usage_lease_status();

CREATE TRIGGER bsb_usage_lease_status_record
  AFTER UPDATE ON better_supabase.usage_leases
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_usage_lease_status();

CREATE POLICY "bsb_status_history_read" ON "better_supabase"."status_history"
  FOR SELECT
  TO "authenticated"
  USING (
CASE subject_type
    WHEN 'work_item'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.work_items s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'change_request'::text THEN (EXISTS ( SELECT 1
       FROM public.change_requests s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'drive_node'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.drive_nodes s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'warranty_claim'::text THEN better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"'::text, 'id'::text, subject_id)
    WHEN 'subscription'::text THEN better_supabase.bsb_record_visible('"better_supabase"."subscriptions"'::text, 'id'::text, subject_id)
    WHEN 'usage_lease'::text THEN better_supabase.bsb_record_visible('"better_supabase"."usage_leases"'::text, 'id'::text, subject_id)
    WHEN 'purchase_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"'::text, 'id'::text, subject_id)
    WHEN 'purchase_requisition'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"'::text, 'id'::text, subject_id)
    WHEN 'transfer'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"'::text, 'id'::text, subject_id)
    WHEN 'stock_count'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_counts"'::text, 'id'::text, subject_id)
    WHEN 'order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."orders"'::text, 'id'::text, subject_id)
    WHEN 'fulfillment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"'::text, 'id'::text, subject_id)
    WHEN 'order_payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_payments"'::text, 'id'::text, subject_id)
    WHEN 'order_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_refunds"'::text, 'id'::text, subject_id)
    WHEN 'return'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_returns"'::text, 'id'::text, subject_id)
    WHEN 'cart'::text THEN better_supabase.bsb_record_visible('"better_supabase"."carts"'::text, 'id'::text, subject_id)
    WHEN 'quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."quotes"'::text, 'id'::text, subject_id)
    WHEN 'invoice'::text THEN better_supabase.bsb_record_visible('"better_supabase"."invoices"'::text, 'id'::text, subject_id)
    WHEN 'application'::text THEN better_supabase.bsb_record_visible('"better_supabase"."applications"'::text, 'id'::text, subject_id)
    WHEN 'job_opening'::text THEN better_supabase.bsb_record_visible('"better_supabase"."job_openings"'::text, 'id'::text, subject_id)
    WHEN 'employee'::text THEN better_supabase.bsb_record_visible('"better_supabase"."employees"'::text, 'id'::text, subject_id)
    WHEN 'billing_charge'::text THEN better_supabase.bsb_record_visible('"better_supabase"."billing_charges"'::text, 'id'::text, subject_id)
    WHEN 'hours_approval'::text THEN better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"'::text, 'id'::text, subject_id)
    WHEN 'work_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."work_orders"'::text, 'id'::text, subject_id)
    WHEN 'dispatch_booking'::text THEN better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"'::text, 'id'::text, subject_id)
    WHEN 'shipment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shipments"'::text, 'id'::text, subject_id)
    WHEN 'contract'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contracts"'::text, 'id'::text, subject_id)
    WHEN 'contract_obligation'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"'::text, 'id'::text, subject_id)
    WHEN 'shift'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shifts"'::text, 'id'::text, subject_id)
    WHEN 'shift_assignment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"'::text, 'id'::text, subject_id)
    WHEN 'shift_swap'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"'::text, 'id'::text, subject_id)
    WHEN 'accounting_entry'::text THEN better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batches"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch_item'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"'::text, 'id'::text, subject_id)
    WHEN 'bank_transaction'::text THEN better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"'::text, 'id'::text, subject_id)
    WHEN 'payroll_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"'::text, 'id'::text, subject_id)
    WHEN 'rfq'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfqs"'::text, 'id'::text, subject_id)
    WHEN 'rfq_quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"'::text, 'id'::text, subject_id)
    WHEN 'rfq_supplier'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"'::text, 'id'::text, subject_id)
    WHEN 'time_rule_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"'::text, 'id'::text, subject_id)
    WHEN 'payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payments"'::text, 'id'::text, subject_id)
    WHEN 'payment_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"'::text, 'id'::text, subject_id)
    WHEN 'payment_dispute'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"'::text, 'id'::text, subject_id)
    WHEN 'payment_mandate'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"'::text, 'id'::text, subject_id)
    WHEN 'credit_grant'::text THEN better_supabase.bsb_record_visible('"better_supabase"."credit_grants"'::text, 'id'::text, subject_id)
    ELSE false
END);

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."status_history"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR
CASE subject_type
    WHEN 'work_item'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.work_items s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'change_request'::text THEN (EXISTS ( SELECT 1
       FROM public.change_requests s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'drive_node'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.drive_nodes s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'warranty_claim'::text THEN better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"'::text, 'id'::text, subject_id)
    WHEN 'subscription'::text THEN better_supabase.bsb_record_visible('"better_supabase"."subscriptions"'::text, 'id'::text, subject_id)
    WHEN 'usage_lease'::text THEN better_supabase.bsb_record_visible('"better_supabase"."usage_leases"'::text, 'id'::text, subject_id)
    WHEN 'purchase_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"'::text, 'id'::text, subject_id)
    WHEN 'purchase_requisition'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"'::text, 'id'::text, subject_id)
    WHEN 'transfer'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"'::text, 'id'::text, subject_id)
    WHEN 'stock_count'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_counts"'::text, 'id'::text, subject_id)
    WHEN 'order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."orders"'::text, 'id'::text, subject_id)
    WHEN 'fulfillment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"'::text, 'id'::text, subject_id)
    WHEN 'order_payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_payments"'::text, 'id'::text, subject_id)
    WHEN 'order_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_refunds"'::text, 'id'::text, subject_id)
    WHEN 'return'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_returns"'::text, 'id'::text, subject_id)
    WHEN 'cart'::text THEN better_supabase.bsb_record_visible('"better_supabase"."carts"'::text, 'id'::text, subject_id)
    WHEN 'quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."quotes"'::text, 'id'::text, subject_id)
    WHEN 'invoice'::text THEN better_supabase.bsb_record_visible('"better_supabase"."invoices"'::text, 'id'::text, subject_id)
    WHEN 'application'::text THEN better_supabase.bsb_record_visible('"better_supabase"."applications"'::text, 'id'::text, subject_id)
    WHEN 'job_opening'::text THEN better_supabase.bsb_record_visible('"better_supabase"."job_openings"'::text, 'id'::text, subject_id)
    WHEN 'employee'::text THEN better_supabase.bsb_record_visible('"better_supabase"."employees"'::text, 'id'::text, subject_id)
    WHEN 'billing_charge'::text THEN better_supabase.bsb_record_visible('"better_supabase"."billing_charges"'::text, 'id'::text, subject_id)
    WHEN 'hours_approval'::text THEN better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"'::text, 'id'::text, subject_id)
    WHEN 'work_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."work_orders"'::text, 'id'::text, subject_id)
    WHEN 'dispatch_booking'::text THEN better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"'::text, 'id'::text, subject_id)
    WHEN 'shipment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shipments"'::text, 'id'::text, subject_id)
    WHEN 'contract'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contracts"'::text, 'id'::text, subject_id)
    WHEN 'contract_obligation'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"'::text, 'id'::text, subject_id)
    WHEN 'shift'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shifts"'::text, 'id'::text, subject_id)
    WHEN 'shift_assignment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"'::text, 'id'::text, subject_id)
    WHEN 'shift_swap'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"'::text, 'id'::text, subject_id)
    WHEN 'accounting_entry'::text THEN better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batches"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch_item'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"'::text, 'id'::text, subject_id)
    WHEN 'bank_transaction'::text THEN better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"'::text, 'id'::text, subject_id)
    WHEN 'payroll_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"'::text, 'id'::text, subject_id)
    WHEN 'rfq'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfqs"'::text, 'id'::text, subject_id)
    WHEN 'rfq_quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"'::text, 'id'::text, subject_id)
    WHEN 'rfq_supplier'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"'::text, 'id'::text, subject_id)
    WHEN 'time_rule_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"'::text, 'id'::text, subject_id)
    WHEN 'payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payments"'::text, 'id'::text, subject_id)
    WHEN 'payment_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"'::text, 'id'::text, subject_id)
    WHEN 'payment_dispute'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"'::text, 'id'::text, subject_id)
    WHEN 'payment_mandate'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"'::text, 'id'::text, subject_id)
    WHEN 'credit_grant'::text THEN better_supabase.bsb_record_visible('"better_supabase"."credit_grants"'::text, 'id'::text, subject_id)
    ELSE false
END));

REVOKE ALL ON FUNCTION "better_supabase"."guard_usage_lease_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_usage_lease_status"() FROM PUBLIC;
