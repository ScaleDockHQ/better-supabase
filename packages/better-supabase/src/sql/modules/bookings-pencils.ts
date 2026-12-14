import type { BookingsEvents } from "../../blocks/bookings/events.ts";
import type { BlockSqlEvents, BlockSqlTableSpec } from "../context.ts";
import type { Parts } from "./bookings-public.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { conflict, fail, lockTable, userGrant } from "../shared.ts";
import { allowed, live } from "./bookings-public.ts";

const PENCIL_PAYLOAD = [
  "organizationId",
  "id",
  "resourceId",
  "sourceType",
  "sourceId",
] as const;

const LOAN_PAYLOAD = [
  "organizationId",
  "id",
  "resourceId",
  "subjectType",
  "subjectId",
] as const;

type PencilEventType =
  | "booking_pencil.created"
  | "booking_pencil.confirmed"
  | "booking_pencil.released"
  | "booking_loan_car.reserved"
  | "booking_loan_car.returned";

/** The events the pencil and loan car functions record. */
export const PENCIL_EVENTS: Pick<
  BlockSqlEvents<BookingsEvents>,
  PencilEventType
> = {
  "booking_pencil.created": {
    subject: "booking-pencils",
    payload: PENCIL_PAYLOAD,
  },
  "booking_pencil.confirmed": {
    subject: "booking-pencils",
    payload: PENCIL_PAYLOAD,
  },
  "booking_pencil.released": {
    subject: "booking-pencils",
    payload: PENCIL_PAYLOAD,
  },
  "booking_loan_car.reserved": {
    subject: "booking-loan-cars",
    payload: LOAN_PAYLOAD,
  },
  "booking_loan_car.returned": {
    subject: "booking-loan-cars",
    payload: LOAN_PAYLOAD,
  },
};

/** The tables of pencil bookings and loan car reservations. */
export const PENCIL_TABLES: Readonly<Record<string, BlockSqlTableSpec>> = {
  pencils: {
    name: "booking_pencils",
    app: {},
    lifecycle: { tenant: "tenant", user: "createdBy", export: true },
    columns: {
      id: "id",
      tenant: "tenant_id",
      resource: "resource_id",
      service: "service_id",
      startsAt: "starts_at",
      endsAt: "ends_at",
      status: "status",
      sourceType: "source_type",
      sourceId: "source_id",
      customerName: "customer_name",
      customerEmail: "customer_email",
      note: "note",
      expiresAt: "expires_at",
      booking: "booking_id",
      decidedAt: "decided_at",
      createdBy: "created_by",
      createdAt: "created_at",
    },
  },
  loanCars: {
    name: "booking_loan_cars",
    app: {},
    lifecycle: { tenant: "tenant", user: "createdBy", export: true },
    columns: {
      id: "id",
      tenant: "tenant_id",
      car: "car_resource_id",
      booking: "booking_id",
      subjectType: "subject_type",
      subjectId: "subject_id",
      startsAt: "starts_at",
      endsAt: "ends_at",
      status: "status",
      mileageOut: "mileage_out",
      mileageIn: "mileage_in",
      createdBy: "created_by",
      createdAt: "created_at",
    },
  },
};

/** The pencil and loan car tables. */
export function pencilTables(p: Parts): string {
  const { ctx, r, b } = p;

  if (!ctx.manages) {
    return "";
  }

  const pencils = ctx.table("pencils");
  const cars = ctx.table("loanCars");
  const k = (column: string): string => ctx.col("pencils", column);
  const c = (column: string): string => ctx.col("loanCars", column);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, p.read) }), { target: table })}`;

  return `
-- A pencil booking: a tentative hold on a resource for a deal or an expected
-- order. It never blocks a real booking; confirming it books the slot.
create table if not exists ${pencils} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${k("service")} uuid references ${p.services} (${p.s("id")}) on delete set null,
  ${k("startsAt")} timestamptz not null,
  ${k("endsAt")} timestamptz not null,
  ${k("status")} text not null default 'pencil' check (${k("status")} in ('pencil', 'confirmed', 'released', 'expired')),
  ${k("sourceType")} text,
  ${k("sourceId")} text,
  ${k("customerName")} text,
  ${k("customerEmail")} text,
  ${k("note")} text,
  ${k("expiresAt")} timestamptz,
  ${k("booking")} uuid references ${p.bookings} (${b("id")}) on delete set null,
  ${k("decidedAt")} timestamptz,
  ${k("createdBy")} uuid,
  ${k("createdAt")} timestamptz not null default now(),
  check (${k("endsAt")} > ${k("startsAt")}),
  check ((${k("sourceType")} is null) = (${k("sourceId")} is null)),
  check ((${k("status")} = 'pencil') = (${k("decidedAt")} is null))
);
create index if not exists ${index("pencils", "resource_idx")} on ${pencils} (${k("resource")}, ${k("startsAt")}) where ${k("status")} = 'pencil';
create index if not exists ${index("pencils", "tenant_idx")} on ${pencils} (${k("tenant")}, ${k("status")});
create index if not exists ${index("pencils", ctx.naming.rename("booking_idx"))} on ${pencils} (${k("booking")});
create index if not exists ${index("pencils", "resource_fk_idx")} on ${pencils} (${k("resource")});
create index if not exists ${index("pencils", "service_idx")} on ${pencils} (${k("service")});
${lockTable(pencils, { read: true })}
${readPolicy("pencils", pencils, k("tenant"))}

-- A loan car (courtesy car) on a planning item: a resource of kind loan_car
-- reserved for the period of a booking or a work order. A car has one
-- reservation at a time.
create table if not exists ${cars} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("car")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${c("booking")} uuid references ${p.bookings} (${b("id")}) on delete set null,
  ${c("subjectType")} text,
  ${c("subjectId")} text,
  ${c("startsAt")} timestamptz not null,
  ${c("endsAt")} timestamptz not null,
  ${c("status")} text not null default 'reserved' check (${c("status")} in ('reserved', 'out', 'returned', 'cancelled')),
  ${c("mileageOut")} integer check (${c("mileageOut")} >= 0),
  ${c("mileageIn")} integer check (${c("mileageIn")} >= 0),
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  check (${c("endsAt")} > ${c("startsAt")}),
  check ((${c("subjectType")} is null) = (${c("subjectId")} is null)),
  check (${c("mileageIn")} is null or ${c("mileageOut")} is null or ${c("mileageIn")} >= ${c("mileageOut")})
);
create index if not exists ${index("loanCars", "car_idx")} on ${cars} (${c("car")}, ${c("startsAt")}) where ${c("status")} in ('reserved', 'out');
create index if not exists ${index("loanCars", "tenant_idx")} on ${cars} (${c("tenant")}, ${c("status")});
create index if not exists ${index("loanCars", ctx.naming.rename("booking_idx"))} on ${cars} (${c("booking")});
create index if not exists ${index("loanCars", "car_fk_idx")} on ${cars} (${c("car")});
${lockTable(cars, { read: true })}
${readPolicy("loanCars", cars, c("tenant"))}
`;
}

/** The pencil and loan car functions. */
export function pencilFunctions(p: Parts): string {
  const { ctx, r, b } = p;

  if (!ctx.manages) {
    return "";
  }

  const pencils = ctx.table("pencils");
  const cars = ctx.table("loanCars");
  const k = (column: string): string => ctx.col("pencils", column);
  const c = (column: string): string => ctx.col("loanCars", column);
  const fn = (name: string): string => ctx.fn(name);

  const pencilJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${k("id")}, 'organizationId', ${row}.${k("tenant")}, 'resourceId', ${row}.${k("resource")}, 'serviceId', ${row}.${k("service")}, 'startsAt', ${row}.${k("startsAt")}, 'endsAt', ${row}.${k("endsAt")}, 'status', ${row}.${k("status")}, 'sourceType', ${row}.${k("sourceType")}, 'sourceId', ${row}.${k("sourceId")}, 'customerName', ${row}.${k("customerName")}, 'customerEmail', ${row}.${k("customerEmail")}, 'note', ${row}.${k("note")}, 'expiresAt', ${row}.${k("expiresAt")}, 'bookingId', ${row}.${k("booking")}, 'decidedAt', ${row}.${k("decidedAt")}, 'createdBy', ${row}.${k("createdBy")}, 'createdAt', ${row}.${k("createdAt")})`;

  const carJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'carId', ${row}.${c("car")}, 'bookingId', ${row}.${c("booking")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'startsAt', ${row}.${c("startsAt")}, 'endsAt', ${row}.${c("endsAt")}, 'status', ${row}.${c("status")}, 'mileageOut', ${row}.${c("mileageOut")}, 'mileageIn', ${row}.${c("mileageIn")}, 'createdBy', ${row}.${c("createdBy")}, 'createdAt', ${row}.${c("createdAt")})`;

  const pencilRecord = (type: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${k("tenant")}, 'id', v_row.${k("id")}, 'resourceId', v_row.${k("resource")}, 'sourceType', v_row.${k("sourceType")}, 'sourceId', v_row.${k("sourceId")})`,
      subject: `'booking-pencils/' || v_row.${k("id")}::text`,
      tenant: `v_row.${k("tenant")}::text`,
      audit: false,
      ...{ summary },
    });

  const carRecord = (type: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'resourceId', v_row.${c("car")}, 'subjectType', v_row.${c("subjectType")}, 'subjectId', v_row.${c("subjectId")})`,
      subject: `'booking-loan-cars/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}::text`,
      audit: false,
    });

  const forbidden = fail("BOOKING_FORBIDDEN", "not allowed to plan bookings");

  return `
-- Pencils a slot: attrs is { resourceId, serviceId, startsAt, endsAt, sourceType,
-- sourceId (a deal or an expected order), customerName, customerEmail, note,
-- expiresAt }. A pencil does not block anything; the answer says how many live
-- bookings it overlaps. Needs the manage permission.
create or replace function ${fn("create_booking_pencil")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_booking_pencil.attrs, '{}'::jsonb);
  v_row ${pencils}%rowtype;
  v_overlaps integer;
begin
  if not ${allowed(p.scope, "create_booking_pencil.tenant", p.manage)} then
    ${forbidden}
  end if;
  if not exists (select 1 from ${p.resources} x where x.${r("id")} = (v_a ->> 'resourceId')::uuid and x.${r("tenant")} = create_booking_pencil.tenant) then
    ${fail("BOOKING_RESOURCE_NOT_FOUND", "no such resource in this organization", "P0002")}
  end if;
  begin
    insert into ${pencils} (${k("tenant")}, ${k("resource")}, ${k("service")}, ${k("startsAt")}, ${k("endsAt")}, ${k("sourceType")}, ${k("sourceId")}, ${k("customerName")}, ${k("customerEmail")}, ${k("note")}, ${k("expiresAt")}, ${k("createdBy")})
    values (create_booking_pencil.tenant, (v_a ->> 'resourceId')::uuid, (v_a ->> 'serviceId')::uuid, (v_a ->> 'startsAt')::timestamptz, (v_a ->> 'endsAt')::timestamptz,
      v_a ->> 'sourceType', v_a ->> 'sourceId', v_a ->> 'customerName', v_a ->> 'customerEmail', v_a ->> 'note', (v_a ->> 'expiresAt')::timestamptz, auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or foreign_key_violation then
    ${fail("BOOKING_PENCIL_INVALID", "a pencil needs a known resource, a start before its end, and a source with both its type and id", "22023")}
  end;
  select count(*) into v_overlaps from ${p.bookings} bk
  where bk.${b("resource")} = v_row.${k("resource")} and ${live(p, "bk")}
    and tstzrange(v_row.${k("startsAt")}, v_row.${k("endsAt")}) && bk.${b("during")};
  ${pencilRecord("booking_pencil.created", "'penciled a booking'")}
  return ${pencilJson("v_row")} || jsonb_build_object('overlaps', v_overlaps);
end;
$$;
${userGrant(`${fn("create_booking_pencil")}(${ctx.idType}, jsonb)`)}

-- Confirms a pencil: books its service on its resource at its start through
-- place_booking, with the pencil's customer. The pencil needs a service. The
-- booking can fail the way any booking can, and the pencil then stays.
create or replace function ${fn("confirm_booking_pencil")}(pencil_id uuid, party integer default 1)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${pencils}%rowtype;
  v_booking jsonb;
begin
  select * into v_row from ${pencils} x where x.${k("id")} = confirm_booking_pencil.pencil_id for update;
  if not found or not ${allowed(p.scope, `v_row.${k("tenant")}`, p.manage)} then
    ${fail("BOOKING_PENCIL_NOT_FOUND", "no such pencil you can change", "P0002")}
  end if;
  if v_row.${k("status")} <> 'pencil' or (v_row.${k("expiresAt")} is not null and v_row.${k("expiresAt")} < now()) then
    ${conflict("BOOKING_PENCIL_CLOSED", "the pencil was already decided or has expired")}
  end if;
  if v_row.${k("service")} is null then
    ${fail("BOOKING_PENCIL_INVALID", "a pencil needs a service before it is confirmed", "22023")}
  end if;
  v_booking := ${fn("place_booking")}(v_row.${k("service")}, v_row.${k("resource")}, v_row.${k("startsAt")},
    jsonb_build_object('name', v_row.${k("customerName")}, 'email', v_row.${k("customerEmail")}), true, auth.uid(), confirm_booking_pencil.party);
  update ${pencils} x set ${k("status")} = 'confirmed', ${k("decidedAt")} = now(), ${k("booking")} = (v_booking ->> 'id')::uuid
  where x.${k("id")} = v_row.${k("id")} returning * into v_row;
  ${pencilRecord("booking_pencil.confirmed", "'confirmed a pencil'")}
  return ${pencilJson("v_row")} || jsonb_build_object('booking', v_booking);
end;
$$;
${userGrant(`${fn("confirm_booking_pencil")}(uuid, integer)`)}

-- Releases a pencil that is no longer wanted. A released one stays for the
-- record. Needs the manage permission.
create or replace function ${fn("release_booking_pencil")}(pencil_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${pencils}%rowtype;
begin
  select * into v_row from ${pencils} x where x.${k("id")} = release_booking_pencil.pencil_id for update;
  if not found or not ${allowed(p.scope, `v_row.${k("tenant")}`, p.manage)} then
    ${fail("BOOKING_PENCIL_NOT_FOUND", "no such pencil you can change", "P0002")}
  end if;
  if v_row.${k("status")} <> 'pencil' then
    ${conflict("BOOKING_PENCIL_CLOSED", "the pencil was already decided")}
  end if;
  update ${pencils} x set ${k("status")} = 'released', ${k("decidedAt")} = now() where x.${k("id")} = v_row.${k("id")} returning * into v_row;
  ${pencilRecord("booking_pencil.released", "'released a pencil'")}
  return ${pencilJson("v_row")};
end;
$$;
${userGrant(`${fn("release_booking_pencil")}(uuid)`)}

-- Marks pencils past their expiry as expired. Returns how many. Safe to run on
-- a schedule; the service role runs it.
create or replace function ${fn("expire_booking_pencils")}()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  update ${pencils} x set ${k("status")} = 'expired', ${k("decidedAt")} = now()
  where x.${k("status")} = 'pencil' and x.${k("expiresAt")} is not null and x.${k("expiresAt")} < now();
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function ${fn("expire_booking_pencils")}() from public, anon, authenticated;
grant execute on function ${fn("expire_booking_pencils")}() to service_role;

-- The pencils of an organization, soonest first. status narrows them, and
-- source narrows to the deal or order they were made for.
create or replace function ${fn("list_booking_pencils")}(tenant ${ctx.idType}, status text default null, source_type text default null, source_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${allowed(p.scope, "list_booking_pencils.tenant", p.read)} then
    ${forbidden}
  end if;
  return (
    select coalesce(jsonb_agg(${pencilJson("q")} order by q.${k("startsAt")}, q.${k("id")}), '[]'::jsonb)
    from ${pencils} q
    where q.${k("tenant")} = list_booking_pencils.tenant
      and (list_booking_pencils.status is null or q.${k("status")} = list_booking_pencils.status)
      and (list_booking_pencils.source_type is null or (q.${k("sourceType")} = list_booking_pencils.source_type and q.${k("sourceId")} = list_booking_pencils.source_id))
  );
end;
$$;
${userGrant(`${fn("list_booking_pencils")}(${ctx.idType}, text, text, text)`)}

-- Reserves a loan car for a period on a planning item (a booking, or a record
-- such as a work order): attrs is { carId, startsAt, endsAt, bookingId,
-- subjectType, subjectId }. The resource must be of kind loan_car and free for
-- the period. Needs the manage permission.
create or replace function ${fn("reserve_loan_car")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(reserve_loan_car.attrs, '{}'::jsonb);
  v_car ${p.resources}%rowtype;
  v_row ${cars}%rowtype;
begin
  if not ${allowed(p.scope, "reserve_loan_car.tenant", p.manage)} then
    ${forbidden}
  end if;
  select * into v_car from ${p.resources} x where x.${r("id")} = (v_a ->> 'carId')::uuid and x.${r("tenant")} = reserve_loan_car.tenant for update;
  if not found or v_car.${r("kind")} <> 'loan_car' or not v_car.${r("active")} then
    ${fail("BOOKING_LOAN_CAR_NOT_FOUND", "no such active loan car in this organization", "P0002")}
  end if;
  if exists (
    select 1 from ${cars} y
    where y.${c("car")} = v_car.${r("id")} and y.${c("status")} in ('reserved', 'out')
      and tstzrange(y.${c("startsAt")}, y.${c("endsAt")}) && tstzrange((v_a ->> 'startsAt')::timestamptz, (v_a ->> 'endsAt')::timestamptz)
  ) then
    ${conflict("BOOKING_LOAN_CAR_BUSY", "the loan car is already reserved for that period")}
  end if;
  begin
    insert into ${cars} (${c("tenant")}, ${c("car")}, ${c("booking")}, ${c("subjectType")}, ${c("subjectId")}, ${c("startsAt")}, ${c("endsAt")}, ${c("createdBy")})
    values (reserve_loan_car.tenant, v_car.${r("id")}, (v_a ->> '${ctx.naming.rename("bookingId")}')::uuid, v_a ->> 'subjectType', v_a ->> 'subjectId',
      (v_a ->> 'startsAt')::timestamptz, (v_a ->> 'endsAt')::timestamptz, auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or foreign_key_violation then
    ${fail("BOOKING_LOAN_CAR_INVALID", "a reservation needs a start before its end, and a subject with both its type and id", "22023")}
  end;
  ${carRecord("booking_loan_car.reserved")}
  return ${carJson("v_row")};
end;
$$;
${userGrant(`${fn("reserve_loan_car")}(${ctx.idType}, jsonb)`)}

-- Moves a loan car reservation along: action is hand_over (reserved to out,
-- with mileage), return (out to returned, with mileage) or cancel (a reserved
-- one). Needs the manage permission.
create or replace function ${fn("update_loan_car")}(reservation_id uuid, action text, mileage integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${cars}%rowtype;
  v_to text;
begin
  select * into v_row from ${cars} x where x.${c("id")} = update_loan_car.reservation_id for update;
  if not found or not ${allowed(p.scope, `v_row.${c("tenant")}`, p.manage)} then
    ${fail("BOOKING_LOAN_CAR_NOT_FOUND", "no such reservation you can change", "P0002")}
  end if;
  v_to := case
    when update_loan_car.action = 'hand_over' and v_row.${c("status")} = 'reserved' then 'out'
    when update_loan_car.action = 'return' and v_row.${c("status")} = 'out' then 'returned'
    when update_loan_car.action = 'cancel' and v_row.${c("status")} = 'reserved' then 'cancelled'
  end;
  if v_to is null then
    if update_loan_car.action not in ('hand_over', 'return', 'cancel') then
      ${fail("BOOKING_LOAN_CAR_INVALID", "action is hand_over, return or cancel", "22023")}
    end if;
    ${conflict("BOOKING_LOAN_CAR_STATE", "the reservation is not in a state that action applies to")}
  end if;
  begin
    update ${cars} x set ${c("status")} = v_to,
      ${c("mileageOut")} = case when v_to = 'out' then update_loan_car.mileage else x.${c("mileageOut")} end,
      ${c("mileageIn")} = case when v_to = 'returned' then update_loan_car.mileage else x.${c("mileageIn")} end
    where x.${c("id")} = v_row.${c("id")} returning * into v_row;
  exception when check_violation then
    ${fail("BOOKING_LOAN_CAR_INVALID", "mileage is zero or more, and a car returns with at least the mileage it left with", "22023")}
  end;
  if v_to = 'returned' then
    ${carRecord("booking_loan_car.returned")}
  end if;
  return ${carJson("v_row")};
end;
$$;
${userGrant(`${fn("update_loan_car")}(uuid, text, integer)`)}

-- The loan car reservations of an organization, soonest first. status and
-- a planning item (subject) narrow them.
create or replace function ${fn("list_loan_cars")}(tenant ${ctx.idType}, status text default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${allowed(p.scope, "list_loan_cars.tenant", p.read)} then
    ${forbidden}
  end if;
  return (
    select coalesce(jsonb_agg(${carJson("q")} order by q.${c("startsAt")}, q.${c("id")}), '[]'::jsonb)
    from ${cars} q
    where q.${c("tenant")} = list_loan_cars.tenant
      and (list_loan_cars.status is null or q.${c("status")} = list_loan_cars.status)
      and (list_loan_cars.subject_type is null or (q.${c("subjectType")} = list_loan_cars.subject_type and q.${c("subjectId")} = list_loan_cars.subject_id))
  );
end;
$$;
${userGrant(`${fn("list_loan_cars")}(${ctx.idType}, text, text, text)`)}
`;
}
