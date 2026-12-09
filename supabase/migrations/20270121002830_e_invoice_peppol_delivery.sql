SET local check_function_bodies = off;

-- The e-invoice tables are small; fail fast rather than queue every read and
-- write behind a long query that holds them.
SET local lock_timeout = '5s';

-- The message id and state checks are replaced below by wider ones: a ready
-- delivery has no message id yet, and the log has three more states. Nothing
-- the old checks allowed is refused.

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore ban-drop-constraint
  DROP CONSTRAINT "bsb_e_invoice_deliveries_message_id_check";

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore ban-drop-constraint
  DROP CONSTRAINT "bsb_e_invoice_deliveries_state_check";

-- record_e_invoice_delivery gets a default on message_id and
-- set_e_invoice_delivery_state a message_id argument; both are created again
-- below with their grants, and a call with the old named arguments still works.
-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text);

-- squawk-ignore ban-drop-function
DROP FUNCTION "api"."set_e_invoice_delivery_state"(uuid, text, text, uuid);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text);

-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."set_e_invoice_delivery_state"(uuid, text, text, uuid);

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD COLUMN "retention_required" boolean NOT NULL DEFAULT false;

-- Every logged document with a message id crossed the network, so it is a fiscal record.
UPDATE "better_supabase"."e_invoice_deliveries" SET "retention_required" = true WHERE "message_id" IS NOT NULL;

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  ADD COLUMN "registration" text;

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  ADD COLUMN "registration_channel" text;

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  ADD COLUMN "registration_reason" text;

-- A ready delivery has no message id until its channel takes it; the
-- message check added below keeps every other state's message id required.
-- squawk places the finding on the ALTER COLUMN line.
ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore ban-drop-not-null
  ALTER COLUMN "message_id" DROP NOT NULL;

CREATE OR REPLACE FUNCTION api.find_e_invoice_delivery (
  channel    text,
  message_id text,
  tenant     uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."find_e_invoice_delivery"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.list_e_invoice_registrations (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_e_invoice_registrations"($1) $function$;

CREATE OR REPLACE FUNCTION api.record_e_invoice_delivery (
  tenant        uuid,
  direction     text,
  channel       text,
  message_id    text DEFAULT NULL::text,
  format        text DEFAULT NULL::text,
  state         text DEFAULT NULL::text,
  invoice       uuid DEFAULT NULL::uuid,
  reason        text DEFAULT NULL::text,
  document_hash text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."record_e_invoice_delivery"($1, $2, $3, $4, $5, $6, $7, $8, $9) $function$;

CREATE OR REPLACE FUNCTION api.set_e_invoice_delivery_state (
  delivery   uuid,
  state      text,
  reason     text DEFAULT NULL::text,
  invoice    uuid DEFAULT NULL::uuid,
  message_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_e_invoice_delivery_state"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION api.set_e_invoice_registration (
  tenant       uuid,
  party_kind   text,
  party_id     text,
  channel      text,
  registration text,
  reason       text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_e_invoice_registration"($1, $2, $3, $4, $5, $6) $function$;

CREATE OR REPLACE FUNCTION better_supabase.find_e_endpoint_party (
  tenant      uuid,
  scheme      text,
  endpoint_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or (find_e_endpoint_party.tenant is not null and coalesce(better_supabase.can('tenant', find_e_endpoint_party.tenant, 'invoices.read'), false))) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('organizationId', e."tenant_id", 'partyKind', e."party_kind", 'partyId', e."party_id")
    from "better_supabase"."e_invoice_endpoints" e
    where (find_e_endpoint_party.tenant is null or e."tenant_id" = find_e_endpoint_party.tenant)
      and e."scheme" = find_e_endpoint_party.scheme
      and lower(e."endpoint_id") = lower(find_e_endpoint_party.endpoint_id)
    order by case e."party_kind" when 'company' then 0 else 1 end, e."created_at"
    limit 1
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.find_e_invoice_delivery (
  channel    text,
  message_id text,
  tenant     uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or (find_e_invoice_delivery.tenant is not null and coalesce(better_supabase.can('tenant', find_e_invoice_delivery.tenant, 'invoices.read'), false))) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    from "better_supabase"."e_invoice_deliveries" x
    where x."channel" = find_e_invoice_delivery.channel
      and x."message_id" = find_e_invoice_delivery.message_id
      and (find_e_invoice_delivery.tenant is null or x."tenant_id" = find_e_invoice_delivery.tenant)
    order by x."created_at"
    limit 1
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_e_invoice_deliveries (
  tenant    uuid,
  direction text DEFAULT NULL::text,
  state     text DEFAULT NULL::text,
  invoice   uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_e_invoice_deliveries.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc)
    from (
      select * from "better_supabase"."e_invoice_deliveries" y
      where y."tenant_id" = list_e_invoice_deliveries.tenant
        and (list_e_invoice_deliveries.direction is null or y."direction" = list_e_invoice_deliveries.direction)
        and (list_e_invoice_deliveries.state is null or y."state" = list_e_invoice_deliveries.state)
        and (list_e_invoice_deliveries.invoice is null or y."invoice_id" = list_e_invoice_deliveries.invoice)
      order by y."created_at" desc
      limit 500
    ) x
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_e_invoice_registrations (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_e_invoice_registrations.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('partyKind', x."party_kind", 'partyId', x."party_id", 'scheme', x."scheme", 'id', x."endpoint_id", 'registration', coalesce(x."registration", 'not_registered'), 'channel', x."registration_channel", 'reason', x."registration_reason", 'updatedAt', x."updated_at") order by x."party_kind" desc, x."party_id")
    from "better_supabase"."e_invoice_endpoints" x
    where x."tenant_id" = list_e_invoice_registrations.tenant
      and x."party_kind" in ('organization', 'legal_entity')
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_e_invoice_delivery (
  tenant        uuid,
  direction     text,
  channel       text,
  message_id    text DEFAULT NULL::text,
  format        text DEFAULT NULL::text,
  state         text DEFAULT NULL::text,
  invoice       uuid DEFAULT NULL::uuid,
  reason        text DEFAULT NULL::text,
  document_hash text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."invoices";
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_state text;
  v_created boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', record_e_invoice_delivery.tenant, 'invoices.send'), false)) then
    raise exception 'not allowed to send invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if record_e_invoice_delivery.direction not in ('outbound', 'inbound') then
    raise exception 'direction is outbound or inbound' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_state := coalesce(record_e_invoice_delivery.state, case
    when record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.message_id is null then 'ready'
    when record_e_invoice_delivery.direction = 'outbound' then 'queued'
    when record_e_invoice_delivery.invoice is null then 'unmatched'
    else 'received' end);
  if v_state not in ('ready', 'queued', 'pending', 'delivered', 'approved', 'rejected', 'received', 'unmatched')
    or (record_e_invoice_delivery.direction = 'outbound' and v_state in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'inbound' and v_state not in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.invoice is null)
    or nullif(trim(record_e_invoice_delivery.channel), '') is null
    or (nullif(trim(record_e_invoice_delivery.message_id), '') is null and v_state <> 'ready') then
    raise exception 'a delivery needs a channel, a message id unless it is ready, and a state that fits its direction (an outbound one an invoice)' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if record_e_invoice_delivery.invoice is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = record_e_invoice_delivery.invoice and x."tenant_id" = record_e_invoice_delivery.tenant;
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  insert into "better_supabase"."e_invoice_deliveries" ("tenant_id", "invoice_id", "direction", "format", "channel", "message_id", "state", "reason", "document_hash", "retention_required")
  values (record_e_invoice_delivery.tenant, record_e_invoice_delivery.invoice, record_e_invoice_delivery.direction, nullif(trim(record_e_invoice_delivery.format), ''), record_e_invoice_delivery.channel, nullif(trim(record_e_invoice_delivery.message_id), ''), v_state, nullif(trim(record_e_invoice_delivery.reason), ''), record_e_invoice_delivery.document_hash, nullif(trim(record_e_invoice_delivery.message_id), '') is not null)
  on conflict ("tenant_id", "channel", "message_id") do nothing
  returning * into v_delivery;
  if v_delivery."id" is null then
    v_created := false;
    select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
    where x."tenant_id" = record_e_invoice_delivery.tenant and x."channel" = record_e_invoice_delivery.channel and x."message_id" = record_e_invoice_delivery.message_id;
  elsif v_row."id" is not null then
    if v_state = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_state <> 'ready' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('created', v_created, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_e_invoice_delivery_state (
  delivery   uuid,
  state      text,
  reason     text DEFAULT NULL::text,
  invoice    uuid DEFAULT NULL::uuid,
  message_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_target uuid;
  v_from text;
  v_to text := set_e_invoice_delivery_state.state;
  v_message text := nullif(trim(set_e_invoice_delivery_state.message_id), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = set_e_invoice_delivery_state.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if not (
    (v_from = 'ready' and v_to in ('queued', 'rejected'))
    or (v_from = 'queued' and v_to in ('pending', 'delivered', 'rejected'))
    or (v_from = 'pending' and v_to in ('delivered', 'rejected'))
    or (v_from = 'delivered' and v_to in ('approved', 'rejected'))
    or (v_from = 'received' and v_to in ('approved', 'rejected'))
    or (v_from = 'unmatched' and v_to in ('received', 'unmatched'))
  ) then
    raise exception 'the delivery can''t move from its state to that one; see the e-invoicing delivery states' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_message is not null and v_delivery."message_id" is not null and v_message <> v_delivery."message_id" then
    raise exception 'the delivery already has another message id' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_message := coalesce(v_delivery."message_id", v_message);
  if v_message is null and v_to <> 'rejected' then
    raise exception 'a ready delivery is queued with the message id the channel gave it' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_target := coalesce(set_e_invoice_delivery_state.invoice, v_delivery."invoice_id");
  if v_to = 'received' and v_target is null then
    raise exception 'a received delivery names the invoice it became' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if v_target is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_target and x."tenant_id" = v_delivery."tenant_id";
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "reason" = nullif(trim(set_e_invoice_delivery_state.reason), ''),
    "invoice_id" = v_target,
    "message_id" = v_message,
    "retention_required" = x."retention_required" or v_message is not null,
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  if v_row."id" is not null then
    if v_to = 'queued' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'approved' then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_e_invoice_registration (
  tenant       uuid,
  party_kind   text,
  party_id     text,
  channel      text,
  registration text,
  reason       text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."e_invoice_endpoints";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', set_e_invoice_registration.tenant, 'invoices.manage'), false)) then
    raise exception 'not allowed to manage invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if set_e_invoice_registration.registration is null
    or set_e_invoice_registration.registration not in ('not_registered', 'sender', 'smp_registration', 'receiver', 'rejected')
    or nullif(trim(set_e_invoice_registration.channel), '') is null
    or length(set_e_invoice_registration.channel) > 100 then
    raise exception 'a registration names its channel and is not_registered, sender, smp_registration, receiver or rejected' using errcode = '22023', hint = 'E_INVOICE_REGISTRATION_INVALID';
  end if;
  update "better_supabase"."e_invoice_endpoints" x set
    "registration" = set_e_invoice_registration.registration,
    "registration_channel" = set_e_invoice_registration.channel,
    "registration_reason" = left(nullif(trim(set_e_invoice_registration.reason), ''), 2000),
    "updated_at" = now()
  where x."tenant_id" = set_e_invoice_registration.tenant
    and x."party_kind" = set_e_invoice_registration.party_kind
    and x."party_id" = set_e_invoice_registration.party_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'set the party''s participant id with set_invoice_e_endpoint first' using errcode = 'P0002', hint = 'E_INVOICE_ENDPOINT_MISSING';
  end if;
  return jsonb_build_object('partyKind', v_row."party_kind", 'partyId', v_row."party_id", 'scheme', v_row."scheme", 'id', v_row."endpoint_id", 'registration', coalesce(v_row."registration", 'not_registered'), 'channel', v_row."registration_channel", 'reason', v_row."registration_reason", 'updatedAt', v_row."updated_at");
end;
$function$;

-- The e-invoice tables hold one row per document or participant id, so
-- validating the checks at once is a short scan. squawk places the finding on
-- the ADD CONSTRAINT line, so the ignore sits directly above that line.
ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_deliveries_message_check" CHECK (((message_id IS NOT NULL) OR (state = 'ready'::text)));

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_deliveries_message_id_check" CHECK (((message_id IS NULL) OR ((length(message_id) >= 1) AND (length(message_id) <= 300))));

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_deliveries_state_check"
    CHECK ((state = ANY (ARRAY['ready'::text, 'queued'::text, 'pending'::text, 'delivered'::text, 'approved'::text, 'rejected'::text, 'received'::text, 'unmatched'::text])));

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_endpoints_registration_channel_check"
    CHECK (((registration_channel IS NULL) OR ((length(registration_channel) >= 1) AND (length(registration_channel) <= 100))));

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_endpoints_registration_check"
    CHECK (((registration IS NULL) OR (registration = ANY (ARRAY['not_registered'::text, 'sender'::text, 'smp_registration'::text, 'receiver'::text, 'rejected'::text]))));

ALTER TABLE "better_supabase"."e_invoice_endpoints"
  -- squawk-ignore constraint-missing-not-valid
  ADD CONSTRAINT "bsb_e_invoice_endpoints_registration_reason_check" CHECK (((registration_reason IS NULL) OR (length(registration_reason) <= 2000)));

CREATE INDEX e_invoice_deliveries_channel_message_idx ON better_supabase.e_invoice_deliveries USING btree (channel, message_id);

REVOKE ALL ON FUNCTION "api"."find_e_invoice_delivery"(text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."find_e_invoice_delivery"(text, text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_e_invoice_registrations"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_e_invoice_registrations"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_e_invoice_registration"(uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_e_invoice_registration"(uuid, text, text, text, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."find_e_invoice_delivery"(text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."find_e_invoice_delivery"(text, text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_e_invoice_registrations"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_e_invoice_registrations"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."record_e_invoice_delivery"(uuid, text, text, text, text, text, uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_e_invoice_delivery_state"(uuid, text, text, uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_e_invoice_registration"(uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_e_invoice_registration"(uuid, text, text, text, text, text) TO "authenticated", "service_role";
