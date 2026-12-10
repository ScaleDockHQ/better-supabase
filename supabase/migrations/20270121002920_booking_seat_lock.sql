SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.place_booking (
  service       uuid,
  resource      uuid,
  starts_at     timestamp with time zone,
  customer      jsonb,
  confirm       boolean,
  customer_user uuid,
  party         integer                  DEFAULT 1,
  hold_until    timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_customer jsonb := coalesce(place_booking.customer, '{}'::jsonb);
  v_party integer := coalesce(place_booking.party, 1);
  v_service "better_supabase"."booking_services"%rowtype;
  v_policy "better_supabase"."booking_policies"%rowtype;
  v_charge "better_supabase"."booking_charges"%rowtype;
  v_capacity integer;
  v_during tstzrange;
  v_blocked tstzrange;
  v_combined uuid[];
  v_status text;
  v_awaiting text;
  v_expires timestamptz;
  v_total integer;
  v_open integer;
  v_free integer[];
  v_need integer;
  v_other uuid;
  v_attempt integer;
  v_token text := encode(extensions.gen_random_bytes(24), 'hex');
  v_id uuid;
  v_booking "better_supabase"."bookings"%rowtype;
  v_calendar uuid;
  v_tz text;
  v_title text;
  v_event uuid;
begin
  select * into v_service from "better_supabase"."booking_services" sv where sv."id" = place_booking.service and sv."active";
  if not found then
    raise exception 'service not found' using errcode = 'P0002', hint = 'BOOKING_SERVICE_NOT_FOUND';
  end if;
  select rs."capacity" into v_capacity from "better_supabase"."booking_resources" rs
    where rs."id" = place_booking.resource and rs."tenant_id" = v_service."tenant_id" and rs."active";
  if not found then
    raise exception 'resource not found' using errcode = 'P0002', hint = 'BOOKING_RESOURCE_NOT_FOUND';
  end if;
  if v_party < 1 or v_party > v_service."max_party" then
    raise exception 'the party is larger than the service allows' using errcode = '22023', hint = 'BOOKING_PARTY_INVALID';
  end if;
  v_during := tstzrange(place_booking.starts_at, place_booking.starts_at + v_service."duration");
  v_blocked := tstzrange(place_booking.starts_at - v_service."buffer_before", upper(v_during) + v_service."buffer_after");
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_booking_reserve"(uuid, uuid, uuid, tstzrange, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::uuid, $4::tstzrange, $5::jsonb)', v_hook::oid::regproc)
        using v_service."tenant_id", place_booking.service, place_booking.resource, v_during, v_customer;
    end if;
  end;
  perform "better_supabase"."expire_booking_holds_in"(place_booking.resource, v_blocked);
  select t.combined into v_combined
  from "better_supabase"."booking_slots"(place_booking.service, place_booking.starts_at, upper(v_during), null, place_booking.resource, v_party) t
  where t.starts_at = place_booking.starts_at;
  if not found then
    raise exception 'that time is not an open slot' using errcode = '23P01', hint = 'BOOKING_SLOT_UNAVAILABLE';
  end if;
  select * into v_policy from "better_supabase"."booking_policies" x where x."service_id" = place_booking.service;
  if place_booking.hold_until is not null then
    v_status := 'hold';
    v_awaiting := 'offer';
    v_expires := place_booking.hold_until;
  elsif coalesce(place_booking.confirm, false) and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_service."tenant_id", 'bookings.manage'), false)) then
    v_status := 'confirmed';
  else
    if v_policy."deposit_amount" > 0 then
      v_awaiting := 'deposit';
    elsif v_policy."confirmation" = 'manual' then
      v_awaiting := 'approval';
    elsif v_policy."auto_confirm_percent" < 100 then
      select sum(rs."capacity"), sum(cardinality("better_supabase"."booking_free_seats"(rs."id", v_blocked))) into v_total, v_open
      from "better_supabase"."booking_resources" rs where rs."id" = place_booking.resource or rs."id" = any (v_combined);
      if (v_total - v_open + v_party) * 100 > v_policy."auto_confirm_percent" * v_total then
        v_awaiting := 'approval';
      end if;
    end if;
    if v_awaiting = 'deposit' then
      v_status := 'hold';
      v_expires := least(now() + v_policy."unpaid_hold_for", place_booking.starts_at);
    elsif v_awaiting = 'approval' then
      v_status := 'hold';
      v_expires := place_booking.starts_at;
    elsif coalesce(place_booking.confirm, false) then
      v_status := 'confirmed';
    else
      v_status := 'hold';
      v_expires := now() + v_service."hold_for";
    end if;
  end if;
  -- One placement per resource at a time, in resource order: a party takes
  -- several seat rows, and two parties taking them at once could each wait on
  -- the other's. The second placement then finds the seats taken.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bsb_booking_seats:' || x::text, 0))
  from unnest(array[place_booking.resource] || coalesce(v_combined, '{}'::uuid[])) x
  order by x;
  for v_attempt in 1..3 loop
    begin
      v_free := "better_supabase"."booking_free_seats"(place_booking.resource, v_blocked);
      if cardinality(v_free) = 0 then
        raise exception using errcode = 'exclusion_violation';
      end if;
      insert into "better_supabase"."bookings" ("tenant_id", "resource_id", "service_id", "seat", "party_size", "awaiting", "during", "blocked", "status", "hold_expires_at", "customer_name", "customer_email", "customer_id", "notes", "access_hash", "created_by")
      values (v_service."tenant_id", place_booking.resource, place_booking.service, v_free[1], v_party, v_awaiting, v_during, v_blocked, v_status, v_expires, v_customer ->> 'name', lower(v_customer ->> 'email'), place_booking.customer_user, v_customer ->> 'notes', encode(extensions.digest(convert_to(v_token, 'utf8'), 'sha256'), 'hex'), auth.uid())
      returning * into v_booking;
      v_need := v_party - 1;
      insert into "better_supabase"."booking_seats" ("booking_id", "tenant_id", "resource_id", "seat", "blocked")
      select v_booking."id", v_booking."tenant_id", place_booking.resource, f, v_blocked from unnest(v_free[2:v_party]) f;
      v_need := v_need - least(cardinality(v_free) - 1, v_need);
      foreach v_other in array coalesce(v_combined, '{}'::uuid[]) loop
        exit when v_need = 0;
        v_free := "better_supabase"."booking_free_seats"(v_other, v_blocked);
        insert into "better_supabase"."booking_seats" ("booking_id", "tenant_id", "resource_id", "seat", "blocked")
        select v_booking."id", v_booking."tenant_id", v_other, f, v_blocked from unnest(v_free[1:v_need]) f;
        v_need := v_need - least(cardinality(v_free), v_need);
      end loop;
      if v_need > 0 then
        raise exception using errcode = 'exclusion_violation';
      end if;
      v_id := v_booking."id";
      exit;
    exception when exclusion_violation then
      v_booking := null;
    end;
  end loop;
  if v_id is null then
    raise exception 'that time was just taken' using errcode = '23P01', hint = 'BOOKING_SLOT_UNAVAILABLE';
  end if;
  perform "better_supabase".emit_event('booking.reserved', jsonb_build_object('organizationId', v_booking."tenant_id", 'id', v_id, 'resourceId', v_booking."resource_id", 'serviceId', v_booking."service_id"), 'bookings/' || v_id::text, (v_booking."tenant_id")::text, null, 'better-supabase/bookings');
  if v_awaiting = 'deposit' then
    insert into "better_supabase"."booking_charges" ("tenant_id", "booking_id", "kind", "amount", "currency")
    values (v_booking."tenant_id", v_booking."id", 'deposit', v_policy."deposit_amount", v_policy."currency")
    returning * into v_charge;
    perform "better_supabase".emit_event('booking.charge_added', jsonb_build_object('organizationId', v_booking."tenant_id", 'id', v_booking."id", 'resourceId', v_booking."resource_id", 'serviceId', v_booking."service_id", 'chargeId', v_charge."id", 'kind', v_charge."kind", 'amount', v_charge."amount", 'currency', v_charge."currency"), 'bookings/' || v_booking."id"::text, (v_booking."tenant_id")::text, null, 'better-supabase/bookings');
  end if;
  if v_status = 'confirmed' then
    select r."calendar_id", r."tz", sv."name" into v_calendar, v_tz, v_title
  from "better_supabase"."booking_resources" r join "better_supabase"."booking_services" sv on sv."id" = v_booking."service_id"
  where r."id" = v_booking."resource_id";
  if v_calendar is not null then
    insert into "better_supabase"."calendar_events" ("tenant_id", "calendar_id", "uid", "title", "starts_at", "ends_at", "tz", "status", "subject_type", "subject_id")
    values (v_booking."tenant_id", v_calendar, 'booking-' || v_booking."id"::text, coalesce(v_booking."customer_name", v_title), lower(v_booking."during"), upper(v_booking."during"), v_tz, 'confirmed', 'booking', v_booking."id"::text)
    on conflict ("calendar_id", "uid", "original_starts_at") do update set "starts_at" = excluded."starts_at", "ends_at" = excluded."ends_at"
    returning "id" into v_event;
    update "better_supabase"."bookings" set "calendar_event_id" = v_event where "id" = v_booking."id";
  end if;
    delete from "better_supabase"."reminders" where "subject_type" = 'booking' and "subject_id" = v_booking."id"::text;
  delete from "better_supabase"."recurrence_rules" where "subject_type" = 'booking' and "subject_id" = v_booking."id"::text;
  insert into "better_supabase"."recurrence_rules" ("tenant_id", "subject_type", "subject_id", "dtstart", "tzid", "rrule")
  select v_booking."tenant_id", 'booking', v_booking."id"::text, lower(v_booking."during"), r."tz", 'FREQ=DAILY;COUNT=1'
  from "better_supabase"."booking_resources" r where r."id" = v_booking."resource_id";
  insert into "better_supabase"."reminders" ("tenant_id", "subject_type", "subject_id", "user_id", "offset_minutes")
  select v_booking."tenant_id", 'booking', v_booking."id"::text, v_booking."customer_id", o
  from "better_supabase"."booking_services" sv, unnest(sv."reminder_offsets") o
  where sv."id" = v_booking."service_id";
    perform "better_supabase".emit_event('booking.confirmed', jsonb_build_object('organizationId', v_booking."tenant_id", 'id', v_id, 'resourceId', v_booking."resource_id", 'serviceId', v_booking."service_id"), 'bookings/' || v_id::text, (v_booking."tenant_id")::text, null, 'better-supabase/bookings');
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_booking_confirm"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  end if;
  if v_status = 'hold' then
    perform "better_supabase"."enqueue_job"(queue => 'bookings.expire-holds', payload => jsonb_build_object('bookingId', v_id), delay => greatest(ceil(extract(epoch from (v_expires - now())))::integer + 1, 1), dedupe_key => 'bookings:expire:' || v_id::text || ':' || extract(epoch from v_expires)::bigint::text, dedupe_running => false);
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_booking_reserve"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return jsonb_build_object('id', v_booking."id", 'resourceId', v_booking."resource_id", 'serviceId', v_booking."service_id", 'seat', v_booking."seat", 'partySize', v_booking."party_size", 'awaiting', v_booking."awaiting", 'noShowAt', v_booking."no_show_at", 'startsAt', lower(v_booking."during"), 'endsAt', upper(v_booking."during"), 'status', v_booking."status", 'holdExpiresAt', v_booking."hold_expires_at", 'customerName', v_booking."customer_name", 'customerEmail', v_booking."customer_email", 'customerUserId', v_booking."customer_id", 'notes', v_booking."notes", 'seriesId', v_booking."series_id", 'createdAt', v_booking."created_at", 'cancelledAt', v_booking."cancelled_at", 'cancelReason', v_booking."cancel_reason", 'archivedAt', v_booking."archived_at") || jsonb_build_object('accessToken', v_token);
end;
$function$;
