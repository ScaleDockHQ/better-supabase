import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { transitionName } from "../machines.ts";
import { loadRecordUnguarded, whenUntouched } from "../record-guard.ts";
import { rowScopeFilter } from "../row-scope-checks.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { DISPATCH_MACHINES } from "./dispatch-machines.ts";
import { asText } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/**
 * The booking functions of `dispatch`: create a booking, move it through its
 * own lifecycle (which moves the work order), keep a journal, and post a done
 * work order once.
 */
export function bookingFunctions(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const orders = ctx.table("workOrders");
  const scopes = rowScopeFilter(ctx, orders);
  const bookings = ctx.table("workOrderBookings");
  const journals = ctx.table("bookingJournals");
  const postings = ctx.table("postings");
  const parts = ctx.table("parts");
  const w = (column: string): string => ctx.col("workOrders", column);
  const b = (column: string): string => ctx.col("workOrderBookings", column);
  const j = (column: string): string => ctx.col("bookingJournals", column);
  const p = (column: string): string => ctx.col("postings", column);
  const q = (column: string): string => ctx.col("parts", column);
  const fn = (name: string): string => ctx.fn(name);
  const keys = moduleOperations("dispatch");
  const read = ctx.permission("read", keys.read);
  const manage = ctx.permission("manage", keys.manage);
  const work = ctx.permission("work", keys.work);
  const duration = sqlString(ctx.text("defaultDuration", "1 hour"));
  const billableBreaks = ctx.flag("billableBreaks", false);

  const has = (logical: string): boolean => ctx.has("workOrders", logical);

  const allowed = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  // The booking's technician holding dispatch.work, or a dispatcher.
  const worker = (row: string): string =>
    `(${allowed(`${row}.${b("tenant")}`, manage)} or (coalesce(${row}.${b("technician")} = auth.uid(), false) and ${ctx.can("tenant", `${row}.${b("tenant")}`, work)}))`;

  const status = (row: string): string =>
    asText(ctx, "workOrders", `${row}.${w("status")}`);

  const bookingJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${b("id")}, 'organizationId', ${row}.${b("tenant")}::text, 'workOrderId', ${row}.${b("workOrder")}, 'technicianId', ${row}.${b("technician")}, 'startsAt', ${row}.${b("startsAt")}, 'endsAt', ${row}.${b("endsAt")}, 'status', ${row}.${b("status")}, 'substatus', ${row}.${b("substatus")}, 'completesWorkOrder', ${row}.${b("completesWorkOrder")}, 'enRouteAt', ${row}.${b("enRouteAt")}, 'arrivedAt', ${row}.${b("arrivedAt")}, 'completedAt', ${row}.${b("completedAt")}, 'cancelledAt', ${row}.${b("cancelledAt")}, 'note', ${row}.${b("note")}, 'createdBy', ${row}.${b("createdBy")}, 'createdAt', ${row}.${b("createdAt")}, 'updatedAt', ${row}.${b("updatedAt")})`;

  const journalJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${j("id")}, 'organizationId', ${row}.${j("tenant")}::text, 'bookingId', ${row}.${j("booking")}, 'kind', ${row}.${j("kind")}, 'startedAt', ${row}.${j("startedAt")}, 'endedAt', ${row}.${j("endedAt")}, 'seconds', extract(epoch from ${row}.${j("endedAt")} - ${row}.${j("startedAt")})::integer, 'billable', ${row}.${j("billable")}, 'recordedBy', ${row}.${j("recordedBy")}, 'createdAt', ${row}.${j("createdAt")})`;

  const postingJson = (row: string, created: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}::text, 'workOrderId', ${row}.${p("workOrder")}, 'lines', ${row}.${p("lines")}, 'billableSeconds', ${row}.${p("billableSeconds")}, 'billableMinutes', round(${row}.${p("billableSeconds")} / 60.0)::integer, 'postedBy', ${row}.${p("postedBy")}, 'postedAt', ${row}.${p("postedAt")}, 'created', ${created})`;

  const bookingSubject = (row: string): string =>
    `'work-orders/' || ${row}.${b("workOrder")}::text`;

  const bookingEvent = (row: string, extra: string): string =>
    `jsonb_build_object('organizationId', ${row}.${b("tenant")}::text, 'id', ${row}.${b("id")}, 'workOrderId', ${row}.${b("workOrder")}, 'technicianId', ${row}.${b("technician")}, 'startsAt', ${row}.${b("startsAt")}, 'endsAt', ${row}.${b("endsAt")}${extra})`;

  const bookingAudit = (row: string, summary: string) => ({
    category: "data" as const,
    targetType: "dispatch_booking",
    recordId: `${row}.${b("id")}::text`,
    summary: sqlString(summary),
  });

  const posted = (orderId: string): string =>
    `exists (select 1 from ${postings} po where po.${p("workOrder")} = ${orderId})`;

  const postedGuard = (orderId: string): string =>
    `  if ${posted(orderId)} then
    ${fail("DISPATCH_POSTED", "the work order is posted and can't change", "55000")}
  end if;`;

  // Sets the column on a work order when the status becomes `to` for the
  // first time; left out when the app maps the column to null.
  const stamp = (logical: string, to: string): string =>
    has(logical)
      ? `\n    ${w(logical)} = case when v_status = '${to}' and x.${w(logical)} is null then now() else x.${w(logical)} end,`
      : "";

  /**
   * Brings the work order (`v_order`, locked) in line with its bookings. The
   * mapping is documented on `workOrderProgress`: the work order is done when
   * the bookings are, on site or en route while a visit is, scheduled while one
   * is booked, and back in the backlog when none is.
   */
  const sync = `
  select
    count(*) filter (where y.${b("status")} in ('scheduled', 'en_route', 'on_site')),
    count(*) filter (where y.${b("status")} = 'completed'),
    count(*) filter (where y.${b("status")} = 'on_site'),
    count(*) filter (where y.${b("status")} = 'en_route'),
    coalesce(bool_or(y.${b("completesWorkOrder")}), false)
  into v_open, v_completed, v_on_site, v_en_route, v_flag
  from ${bookings} y where y.${b("workOrder")} = v_order.${w("id")};
  v_status := case
    when v_flag or (v_open = 0 and v_completed > 0) then 'done'
    when v_open = 0 then 'unscheduled'
    when v_on_site > 0 then 'on_site'
    when v_en_route > 0 then 'en_route'
    else 'scheduled'
  end;
  select * into v_focal from ${bookings} y
  where y.${b("workOrder")} = v_order.${w("id")} and y.${b("status")} <> 'cancelled'
  order by
    case y.${b("status")} when 'on_site' then 0 when 'en_route' then 1 when 'scheduled' then 2 else 3 end,
    case when y.${b("status")} = 'completed' then null else y.${b("startsAt")} end nulls last,
    y.${b("endsAt")} desc, y.${b("id")}
  limit 1;
  v_from := ${status("v_order")};
  update ${orders} x set
    ${w("status")} = ${ctx.cast("workOrders", "status", "v_status")},
    ${w("technician")} = v_focal.${b("technician")},
    ${w("startsAt")} = v_focal.${b("startsAt")},
    ${w("endsAt")} = v_focal.${b("endsAt")},${stamp("enRouteAt", "en_route")}${stamp("arrivedAt", "on_site")}
    ${w("completedAt")} = case when v_status = 'done' and x.${w("completedAt")} is null then now() else x.${w("completedAt")} end,
    ${w("updatedAt")} = now()
  where x.${w("id")} = v_order.${w("id")}
  returning * into v_order;
  if v_from is distinct from v_status then
    ${ctx.record({
      type: "work_order.status_changed",
      payload: `jsonb_build_object('organizationId', v_order.${w("tenant")}::text, 'id', v_order.${w("id")}, 'from', v_from, 'to', v_status, 'transition', ${transitionName(ctx, DISPATCH_MACHINES, "workOrders", "v_from", "v_status")}, 'technicianId', v_order.${w("technician")}, 'startsAt', v_order.${w("startsAt")})`,
      subject: `'work-orders/' || v_order.${w("id")}::text`,
      tenant: `v_order.${w("tenant")}`,
      audit: {
        category: "data" as const,
        targetType: "work_order",
        recordId: `v_order.${w("id")}::text`,
        targetLabel: `v_order.${w("title")}`,
        summary: `'work order ' || replace(v_status, '_', ' ')`,
      },
    })}
  end if;`;

  const syncDeclare = `
  v_order ${orders}%rowtype;
  v_focal ${bookings}%rowtype;
  v_open bigint;
  v_completed bigint;
  v_on_site bigint;
  v_en_route bigint;
  v_flag boolean;
  v_status text;
  v_from text;`;

  // Fails unless the technician can do field work here and has no other
  // live booking in the slot; the advisory lock is the one the work order
  // slots use, so both kinds of slot serialize per technician.
  const slotChecks = (
    tenant: string,
    technician: string,
    starts: string,
    ends: string,
    except: string,
  ): string => `  if not ${ctx.scope.canUser(technician, tenant, work)} then
    ${fail("DISPATCH_TECHNICIAN_INVALID", "the technician is not a member who can do field work here", "22023")}
  end if;
  if ${ends} <= ${starts} then
    ${fail("DISPATCH_SLOT_INVALID", "a slot ends after it starts", "22023")}
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bsb:dispatch:' || ${technician}::text, 0));
  if exists (
    select 1 from ${bookings} o
    where o.${b("tenant")} = ${tenant} and o.${b("technician")} = ${technician}
      and o.${b("id")} is distinct from ${except}
      and o.${b("status")} in ('scheduled', 'en_route', 'on_site')
      and o.${b("startsAt")} < ${ends} and o.${b("endsAt")} > ${starts}
  ) then
    ${fail("DISPATCH_SLOT_TAKEN", "the technician already has a booking in that slot", "23P01")}
  end if;`;

  const created = (row: string) =>
    ctx.record({
      type: "dispatch_booking.created",
      payload: bookingEvent(row, ""),
      subject: bookingSubject(row),
      tenant: `${row}.${b("tenant")}`,
      audit: bookingAudit(row, "created booking"),
    });

  const changed = ctx.record({
    type: "dispatch_booking.status_changed",
    payload: bookingEvent(
      "v_row",
      `, 'from', v_from_booking, 'to', v_row.${b("status")}, 'transition', ${transitionName(ctx, DISPATCH_MACHINES, "workOrderBookings", "v_from_booking", `v_row.${b("status")}`)}, 'completesWorkOrder', v_row.${b("completesWorkOrder")}`,
    ),
    subject: bookingSubject("v_row"),
    tenant: `v_row.${b("tenant")}`,
    audit: {
      ...bookingAudit("v_row", "booking"),
      summary: `'booking ' || replace(v_row.${b("status")}, '_', ' ')`,
    },
  });

  return `
-- Books a technician for a visit to a work order: the slot must be free, and
-- the work order follows its bookings from then on.
create or replace function ${fn("create_dispatch_booking")}(work_order_id uuid, technician uuid, starts_at timestamptz, ends_at timestamptz default null, substatus text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare${syncDeclare}
  v_row ${bookings}%rowtype;
  v_starts timestamptz := create_dispatch_booking.starts_at;
  v_ends timestamptz;
begin
  select * into v_order from ${orders} x where x.${w("id")} = create_dispatch_booking.work_order_id for update;
  if not found or not ${allowed(`v_order.${w("tenant")}`, manage)} then
    ${fail("DISPATCH_NOT_FOUND", "work order not found", "P0002")}
  end if;
  if ${status("v_order")} in ('done', 'cancelled') then
    ${fail("DISPATCH_STATUS_INVALID", "a done or cancelled work order takes no booking", "55000")}
  end if;
${postedGuard(`v_order.${w("id")}`)}
  if v_starts is null then
    ${fail("DISPATCH_SLOT_INVALID", "a booking needs a start", "22023")}
  end if;
  v_ends := coalesce(create_dispatch_booking.ends_at, v_starts + ${duration}::interval);
${slotChecks(`v_order.${w("tenant")}`, "create_dispatch_booking.technician", "v_starts", "v_ends", "null::uuid")}
  begin
    insert into ${bookings} (${b("tenant")}, ${b("workOrder")}, ${b("technician")}, ${b("startsAt")}, ${b("endsAt")}, ${b("substatus")}, ${b("createdBy")})
    values (v_order.${w("tenant")}, v_order.${w("id")}, create_dispatch_booking.technician, v_starts, v_ends, nullif(btrim(create_dispatch_booking.substatus), ''), auth.uid())
    returning * into v_row;
  exception when check_violation then
    ${fail("DISPATCH_BOOKING_INVALID", "a substatus has 1 to 60 characters", "22023")}
  end;
  ${created("v_row")}${sync}
  return ${bookingJson("v_row")};
end;
$$;
${userGrant(`${fn("create_dispatch_booking")}(uuid, uuid, timestamptz, timestamptz, text)`)}

-- Moves a booking on: en_route, on_site, completed or cancelled. The booking's
-- technician moves their own bookings with dispatch.work; cancelling needs
-- dispatch.manage. completes_work_order marks a completed visit as the one
-- that finished the job: the work order is done, and its other live bookings
-- are cancelled.
create or replace function ${fn("set_dispatch_booking_status")}(booking_id uuid, status text, note text default null, completes_work_order boolean default false, substatus text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare${syncDeclare}
  v_row ${bookings}%rowtype;
  v_from_booking text;
  v_to text := set_dispatch_booking_status.status;
begin
  select o.* into v_order from ${orders} o
  join ${bookings} y on y.${b("workOrder")} = o.${w("id")}
  where y.${b("id")} = set_dispatch_booking_status.booking_id
  for update of o;
  select * into v_row from ${bookings} y where y.${b("id")} = set_dispatch_booking_status.booking_id for update;
  if not found or not ${worker("v_row")} then
    ${fail("DISPATCH_NOT_FOUND", "booking not found", "P0002")}
  end if;
  if ${status("v_order")} = 'cancelled' then
    ${fail("DISPATCH_STATUS_INVALID", "a cancelled work order takes no booking changes", "55000")}
  end if;
${postedGuard(`v_row.${b("workOrder")}`)}
  v_from_booking := v_row.${b("status")};
  if v_to = v_from_booking then
    return ${bookingJson("v_row")};
  end if;
  if not (
    (v_to = 'en_route' and v_from_booking = 'scheduled')
    or (v_to = 'on_site' and v_from_booking in ('scheduled', 'en_route'))
    or (v_to = 'completed' and v_from_booking = 'on_site')
    or (v_to = 'cancelled' and v_from_booking in ('scheduled', 'en_route', 'on_site'))
  ) then
    ${fail("DISPATCH_TRANSITION_INVALID", "a booking can't move to that status from where it is", "55000")}
  end if;
  if v_to = 'cancelled' and not ${allowed(`v_row.${b("tenant")}`, manage)} then
    ${fail("DISPATCH_FORBIDDEN", "only a dispatcher can cancel a booking")}
  end if;
  if coalesce(set_dispatch_booking_status.completes_work_order, false) and v_to <> 'completed' then
    ${fail("DISPATCH_BOOKING_INVALID", "only a completed booking can complete the work order", "22023")}
  end if;
  update ${bookings} y set
    ${b("status")} = v_to,
    ${b("enRouteAt")} = case when v_to = 'en_route' then now() else y.${b("enRouteAt")} end,
    ${b("arrivedAt")} = case when v_to = 'on_site' then now() else y.${b("arrivedAt")} end,
    ${b("completedAt")} = case when v_to = 'completed' then now() else y.${b("completedAt")} end,
    ${b("cancelledAt")} = case when v_to = 'cancelled' then now() else y.${b("cancelledAt")} end,
    ${b("completesWorkOrder")} = (v_to = 'completed' and coalesce(set_dispatch_booking_status.completes_work_order, false)),
    ${b("substatus")} = coalesce(nullif(btrim(set_dispatch_booking_status.substatus), ''), y.${b("substatus")}),
    ${b("note")} = coalesce(set_dispatch_booking_status.note, y.${b("note")}),
    ${b("updatedAt")} = now()
  where y.${b("id")} = v_row.${b("id")}
  returning * into v_row;
  if v_row.${b("completesWorkOrder")} then
    update ${bookings} y set ${b("status")} = 'cancelled', ${b("cancelledAt")} = now(), ${b("updatedAt")} = now()
    where y.${b("workOrder")} = v_row.${b("workOrder")} and y.${b("id")} <> v_row.${b("id")}
      and y.${b("status")} in ('scheduled', 'en_route', 'on_site');
  end if;
  ${changed}${sync}
  return ${bookingJson("v_row")};
end;
$$;
${userGrant(`${fn("set_dispatch_booking_status")}(uuid, text, text, boolean, text)`)}

-- A work order's bookings, by start; empty for a caller who can't read it.
create or replace function ${fn("list_dispatch_bookings")}(work_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_order ${orders}%rowtype;
begin
  select * into v_order from ${orders} x where x.${w("id")} = list_dispatch_bookings.work_order_id;
  if not found or not (
    ${allowed(`v_order.${w("tenant")}`, read)}
    or exists (
      select 1 from ${bookings} y
      where y.${b("workOrder")} = v_order.${w("id")} and y.${b("technician")} = auth.uid()
        and ${ctx.can("tenant", `y.${b("tenant")}`, work)}
    )
  )${scopes.hidden("v_order")} then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(${bookingJson("y")} order by y.${b("startsAt")}, y.${b("id")}), '[]'::jsonb)
    from ${bookings} y where y.${b("workOrder")} = v_order.${w("id")}
  );
end;
$$;
${userGrant(`${fn("list_dispatch_bookings")}(uuid)`)}

-- The roll-up of a work order's bookings (unscheduled, scheduled, in_progress
-- or completed), its billable seconds and whether it is posted; null for a
-- caller who can't read it.
create or replace function ${fn("get_work_order_progress")}(work_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_order ${orders}%rowtype;
  v_open bigint;
  v_completed bigint;
  v_active bigint;
  v_flag boolean;
  v_progress text;
  v_seconds bigint;
begin
  select * into v_order from ${orders} x where x.${w("id")} = get_work_order_progress.work_order_id;
  if not found or not ${allowed(`v_order.${w("tenant")}`, read)}${scopes.hidden("v_order")} then
    return null;
  end if;
  select
    count(*) filter (where y.${b("status")} in ('scheduled', 'en_route', 'on_site')),
    count(*) filter (where y.${b("status")} = 'completed'),
    count(*) filter (where y.${b("status")} in ('en_route', 'on_site')),
    coalesce(bool_or(y.${b("completesWorkOrder")}), false)
  into v_open, v_completed, v_active, v_flag
  from ${bookings} y where y.${b("workOrder")} = v_order.${w("id")};
  v_progress := case
    when v_flag or (v_open = 0 and v_completed > 0) then 'completed'
    when v_open = 0 then 'unscheduled'
    when v_completed > 0 or v_active > 0 then 'in_progress'
    else 'scheduled'
  end;
  select coalesce(sum(extract(epoch from z.${j("endedAt")} - z.${j("startedAt")}))::bigint, 0) into v_seconds
  from ${journals} z join ${bookings} y on y.${b("id")} = z.${j("booking")}
  where y.${b("workOrder")} = v_order.${w("id")} and z.${j("billable")};
  return jsonb_build_object('workOrderId', v_order.${w("id")}, 'progress', v_progress, 'billableSeconds', v_seconds, 'billableMinutes', round(v_seconds / 60.0)::integer, 'posted', ${posted(`v_order.${w("id")}`)});
end;
$$;
${userGrant(`${fn("get_work_order_progress")}(uuid)`)}

-- Records time on a booking: working, travel or break. Working and travel are
-- billable unless billable says otherwise; a break is billable only when the
-- app turned on blocks.dispatch.options.billableBreaks and billable says so.
create or replace function ${fn("record_booking_journal")}(booking_id uuid, kind text, started_at timestamptz, ended_at timestamptz, billable boolean default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${bookings}%rowtype;
  v_row ${journals}%rowtype;
  v_billable boolean;
begin
  select * into v_booking from ${bookings} y where y.${b("id")} = record_booking_journal.booking_id;
  if not found or not ${worker("v_booking")} then
    ${fail("DISPATCH_NOT_FOUND", "booking not found", "P0002")}
  end if;
${postedGuard(`v_booking.${b("workOrder")}`)}
  if v_booking.${b("status")} = 'cancelled' then
    ${fail("DISPATCH_STATUS_INVALID", "a cancelled booking takes no time", "55000")}
  end if;
  if record_booking_journal.kind = 'break' then
    v_billable := coalesce(record_booking_journal.billable, false);
    if v_billable and not ${billableBreaks ? "true" : "false"} then
      ${fail("DISPATCH_JOURNAL_INVALID", "a break is billable only when billableBreaks is on", "22023")}
    end if;
  else
    v_billable := coalesce(record_booking_journal.billable, true);
  end if;
  begin
    insert into ${journals} (${j("tenant")}, ${j("booking")}, ${j("kind")}, ${j("startedAt")}, ${j("endedAt")}, ${j("billable")}, ${j("recordedBy")})
    values (v_booking.${b("tenant")}, v_booking.${b("id")}, record_booking_journal.kind, record_booking_journal.started_at, record_booking_journal.ended_at, v_billable, auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation then
    ${fail("DISPATCH_JOURNAL_INVALID", "a journal entry is working, travel or break time that ends after it starts", "22023")}
  end;
  return ${journalJson("v_row")};
end;
$$;
${userGrant(`${fn("record_booking_journal")}(uuid, text, timestamptz, timestamptz, boolean)`)}

-- A booking's journal, oldest first.
create or replace function ${fn("list_booking_journals")}(booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${bookings}%rowtype;
begin
  select * into v_booking from ${bookings} y where y.${b("id")} = list_booking_journals.booking_id;
  if not found or not (${allowed(`v_booking.${b("tenant")}`, read)} or ${worker("v_booking")})${scopes.hiddenId(`v_booking.${b("workOrder")}`)} then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(${journalJson("z")} order by z.${j("startedAt")}, z.${j("id")}), '[]'::jsonb)
    from ${journals} z where z.${j("booking")} = v_booking.${b("id")}
  );
end;
$$;
${userGrant(`${fn("list_booking_journals")}(uuid)`)}

-- Removes a journal entry recorded by mistake, until the work order is posted.
create or replace function ${fn("delete_booking_journal")}(journal_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${journals}%rowtype;
  v_booking ${bookings}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_row from ${journals} z where z.${j("id")} = delete_booking_journal.journal_id for update;`, "return false;", "guard in function")}
  select * into v_booking from ${bookings} y where y.${b("id")} = v_row.${j("booking")};
  if not ${worker("v_booking")} then
    return false;
  end if;
${postedGuard(`v_booking.${b("workOrder")}`)}
  delete from ${journals} z where z.${j("id")} = v_row.${j("id")};
  return true;
end;
$$;
${userGrant(`${fn("delete_booking_journal")}(uuid)`)}

-- Posts a done work order, once: its billable journal time (per technician,
-- labor and travel) and its parts become the lines a billing step takes. A
-- second call returns the posting that exists and writes nothing, so the
-- lines are never duplicated. Needs dispatch.manage, the back office, not the
-- technician who completed the work.
-- @bsb-human-only
create or replace function ${fn("post_work_order")}(work_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_order ${orders}%rowtype;
  v_row ${postings}%rowtype;
  v_lines jsonb;
  v_seconds bigint;
begin
  select * into v_order from ${orders} x where x.${w("id")} = post_work_order.work_order_id for update;
  if not found or not ${allowed(`v_order.${w("tenant")}`, manage)} then
    ${fail("DISPATCH_NOT_FOUND", "work order not found", "P0002")}
  end if;
  select * into v_row from ${postings} po where po.${p("workOrder")} = v_order.${w("id")};
  if found then
    return ${postingJson("v_row", "false")};
  end if;
  if ${status("v_order")} <> 'done' or exists (
    select 1 from ${bookings} y
    where y.${b("workOrder")} = v_order.${w("id")} and y.${b("status")} in ('scheduled', 'en_route', 'on_site')
  ) then
    ${fail("DISPATCH_STATUS_INVALID", "only a done work order without live bookings can be posted", "55000")}
  end if;
  with time_lines as (
    select y.${b("technician")} as technician,
      case z.${j("kind")} when 'working' then 'labor' else z.${j("kind")} end as kind,
      sum(extract(epoch from z.${j("endedAt")} - z.${j("startedAt")}))::bigint as seconds
    from ${journals} z join ${bookings} y on y.${b("id")} = z.${j("booking")}
    where y.${b("workOrder")} = v_order.${w("id")} and z.${j("billable")}
    group by y.${b("technician")}, case z.${j("kind")} when 'working' then 'labor' else z.${j("kind")} end
  )
  select
    coalesce((select jsonb_agg(jsonb_build_object('type', 'time', 'kind', t.kind, 'technicianId', t.technician, 'seconds', t.seconds, 'minutes', round(t.seconds / 60.0)::integer) order by t.technician, t.kind) from time_lines t), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('type', 'part', 'partId', y.${q("id")}, 'name', y.${q("name")}, 'quantity', y.${q("quantity")}::text, 'unit', ${ctx.has("parts", "unit") ? `y.${q("unit")}` : "null"}, 'variantId', y.${q("variant")}) order by y.${q("createdAt")}, y.${q("id")}) from ${parts} y where y.${q("workOrder")} = v_order.${w("id")}), '[]'::jsonb),
    coalesce((select sum(t.seconds) from time_lines t), 0)
  into v_lines, v_seconds;
  ${whenUntouched(
    `insert into ${postings} (${p("tenant")}, ${p("workOrder")}, ${p("lines")}, ${p("billableSeconds")}, ${p("postedBy")})
  values (v_order.${w("tenant")}, v_order.${w("id")}, v_lines, v_seconds, auth.uid())
  on conflict (${p("workOrder")}) do nothing
  returning * into v_row;`,
    `select * into v_row from ${postings} po where po.${p("workOrder")} = v_order.${w("id")};
    return ${postingJson("v_row", "false")};`,
  )}
  ${ctx.record({
    type: "work_order.posted",
    payload: `jsonb_build_object('organizationId', v_row.${p("tenant")}::text, 'id', v_row.${p("workOrder")}, 'postingId', v_row.${p("id")}, 'billableSeconds', v_row.${p("billableSeconds")}, 'lines', jsonb_array_length(v_row.${p("lines")}))`,
    subject: `'work-orders/' || v_row.${p("workOrder")}::text`,
    tenant: `v_row.${p("tenant")}`,
    audit: {
      category: "data" as const,
      targetType: "work_order",
      recordId: `v_row.${p("workOrder")}::text`,
      targetLabel: `v_order.${w("title")}`,
      summary: sqlString("posted work order"),
    },
  })}
  return ${postingJson("v_row", "true")};
end;
$$;
${userGrant(`${fn("post_work_order")}(uuid)`)}

-- The posting of a work order, or null when it is not posted or the caller
-- can't read it.
create or replace function ${fn("get_work_order_posting")}(work_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${postings}%rowtype;
begin
  select * into v_row from ${postings} po where po.${p("workOrder")} = get_work_order_posting.work_order_id;
  if not found or not ${allowed(`v_row.${p("tenant")}`, read)}${scopes.hiddenId(`v_row.${p("workOrder")}`)} then
    return null;
  end if;
  return ${postingJson("v_row", "false")};
end;
$$;
${userGrant(`${fn("get_work_order_posting")}(uuid)`)}
`;
}
