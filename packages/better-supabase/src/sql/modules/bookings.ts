import type { BookingsEvents } from "../../blocks/bookings/events.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Parts } from "./bookings-public.ts";

import { sqlIdent } from "../../core/template.ts";
import { guestOr } from "../guest-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import {
  conflict,
  fail,
  lockTable,
  schemaPreamble,
  serviceGrant,
  sha256HexSql,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import * as archive from "./bookings-archive.ts";
import {
  addCharge,
  autoConfirmBpsUpgrade,
  CAPACITY_EVENTS,
  CAPACITY_TABLES,
  capacityFunctions,
  capacityTables,
  endOffer,
  expireJob,
  seatFunctions,
  voidDeposit,
} from "./bookings-capacity.ts";
import { contract } from "./bookings-contract.ts";
import {
  customerEmailChecks,
  customerEmailUpgrade,
} from "./bookings-emails.ts";
import { catalogLists, customerList } from "./bookings-lists.ts";
import { bookingPages } from "./bookings-pages.ts";
import {
  PENCIL_EVENTS,
  PENCIL_TABLES,
  pencilFunctions,
  pencilTables,
} from "./bookings-pencils.ts";
import {
  BOOKINGS_CONTRIBUTES,
  allowed,
  bookingJson as bookingJsonOf,
  calendarMirror,
  publicBooking,
  record,
  recurringOn,
  reminderMirror,
} from "./bookings-public.ts";
import { bookWithReminder } from "./bookings-reminder.ts";
import {
  SERIES_TABLES,
  seriesFunctions,
  seriesTables,
} from "./bookings-series.ts";
import {
  resourceMissing,
  seen,
  serviceMissing,
  slots,
} from "./bookings-slots.ts";
import { moduleOperations } from "./permissions-model.ts";

const PAYLOAD = ["organizationId", "id", "resourceId", "serviceId"] as const;

const EVENTS: BlockSqlEvents<BookingsEvents> = {
  "booking.reserved": { subject: "bookings", payload: PAYLOAD },
  "booking.confirmed": { subject: "bookings", payload: PAYLOAD },
  "booking.cancelled": { subject: "bookings", payload: PAYLOAD },
  "booking.expired": { subject: "bookings", payload: PAYLOAD },
  "booking.rescheduled": { subject: "bookings", payload: PAYLOAD },
  ...archive.ARCHIVE_EVENTS,
  ...CAPACITY_EVENTS,
  ...PENCIL_EVENTS,
};

const NAMES: BlockSqlNames = {
  entities: {
    booking: {
      table: "bookings",
      singular: "booking",
      primary: true,
      subject: {
        title: "customerName",
        permissions: { read: "read", write: "manage" },
        search: { title: "customerName", body: [] },
      },
    },
  },
  events: EVENTS,
  hooks: [
    "before_booking_reserve",
    "after_booking_reserve",
    "after_booking_confirm",
    "after_booking_cancel",
  ],
  options: ["recurring", "ranges", "calendar", "slotRange", "dueEvents"],
  tables: {
    resources: {
      name: "booking_resources",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        kind: "kind",
        capacity: "capacity",
        tz: "tz",
        calendar: "calendar_id",
        host: "host_id",
        checkBusy: "check_busy",
        active: "active",
        createdAt: "created_at",
      },
      optional: ["calendar", "host", "checkBusy"],
    },
    availability: {
      name: "booking_availability",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        resource: "resource_id",
        weekday: "weekday",
        startsAt: "starts_at",
        endsAt: "ends_at",
      },
    },
    exceptions: {
      name: "booking_exceptions",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        resource: "resource_id",
        during: "during",
        available: "available",
        reason: "reason",
      },
    },
    services: {
      name: "booking_services",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        duration: "duration",
        bufferBefore: "buffer_before",
        bufferAfter: "buffer_after",
        resourceKinds: "resource_kinds",
        step: "step",
        minNotice: "min_notice",
        holdFor: "hold_for",
        reminderOffsets: "reminder_offsets",
        horizon: "horizon",
        maxParty: "max_party",
        active: "active",
        createdAt: "created_at",
      },
      optional: ["reminderOffsets"],
    },
    bookings: {
      name: "bookings",
      app: {},
      lifecycle: { tenant: "tenant", user: "customerUser", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        resource: "resource_id",
        service: "service_id",
        seat: "seat",
        during: "during",
        blocked: "blocked",
        status: "status",
        holdExpiresAt: "hold_expires_at",
        customerName: "customer_name",
        customerEmail: "customer_email",
        customerUser: "customer_id",
        notes: "notes",
        accessHash: "access_hash",
        calendarEvent: "calendar_event_id",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
        cancelledAt: "cancelled_at",
        cancelReason: "cancel_reason",
        archivedAt: "archived_at",
        series: "series_id",
        partySize: "party_size",
        awaiting: "awaiting",
        noShowAt: "no_show_at",
      },
      optional: ["notes", "calendarEvent", "createdBy", "series", "archivedAt"],
      typed: ["status"],
    },
    ...SERIES_TABLES,
    ...CAPACITY_TABLES,
    ...PENCIL_TABLES,
  },
};

function tables(p: Parts): string {
  const { ctx, r, av, x, s, b } = p;

  if (!ctx.manages) {
    return "";
  }

  return `create extension if not exists btree_gist with schema extensions;
create table if not exists ${p.resources} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("name")} text not null check (length(${r("name")}) between 1 and 120),
  ${r("kind")} text not null default 'staff',
  ${r("capacity")} integer not null default 1 check (${r("capacity")} between 1 and 1000),
  ${r("tz")} text not null default 'UTC',
  ${r("calendar")} uuid,
  ${r("host")} uuid,
  ${r("checkBusy")} boolean not null default false,
  ${r("active")} boolean not null default true,
  ${r("createdAt")} timestamptz not null default now()
);
alter table ${p.resources} add column if not exists ${r("host")} uuid;
alter table ${p.resources} add column if not exists ${r("checkBusy")} boolean not null default false;
${lockTable(p.resources, { read: true })}
create index if not exists ${sqlIdent(`${ctx.tableName("resources").name}_tenant_idx`)} on ${p.resources} (${r("tenant")});
${renderPolicy(makePolicy({ table: p.resources, name: ctx.naming.rename("booking_resources_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(r("tenant"), p.read)} or ${ctx.scope.check(r("tenant"), p.create)}` }), { target: p.resources })}
create table if not exists ${p.availability} (
  ${av("id")} uuid primary key default gen_random_uuid(),
  ${av("tenant")} ${ctx.idType} not null,
  ${av("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${av("weekday")} smallint not null check (${av("weekday")} between 1 and 7),
  ${av("startsAt")} time not null,
  ${av("endsAt")} time not null,
  check (${av("endsAt")} > ${av("startsAt")})
);
create index if not exists ${ctx.naming.rename("booking_availability_resource_idx")} on ${p.availability} (${av("resource")}, ${av("weekday")});
${lockTable(p.availability, { read: true })}
${renderPolicy(makePolicy({ table: p.availability, name: ctx.naming.rename("booking_availability_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(av("tenant"), p.read)} or ${ctx.scope.check(av("tenant"), p.create)}` }), { target: p.availability })}
create table if not exists ${p.exceptions} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("tenant")} ${ctx.idType} not null,
  ${x("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${x("during")} tstzrange not null check (not isempty(${x("during")})),
  ${x("available")} boolean not null default false,
  ${x("reason")} text
);
create index if not exists ${ctx.naming.rename("booking_exceptions_resource_idx")} on ${p.exceptions} using gist (${x("resource")}, ${x("during")});
${lockTable(p.exceptions, { read: true })}
${renderPolicy(makePolicy({ table: p.exceptions, name: ctx.naming.rename("booking_exceptions_read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(x("tenant"), p.read) }), { target: p.exceptions })}
create table if not exists ${p.services} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("name")} text not null check (length(${s("name")}) between 1 and 120),
  ${s("duration")} interval not null check (${s("duration")} > interval '0'),
  ${s("bufferBefore")} interval not null default interval '0' check (${s("bufferBefore")} >= interval '0'),
  ${s("bufferAfter")} interval not null default interval '0' check (${s("bufferAfter")} >= interval '0'),
  ${s("resourceKinds")} text[] not null default '{}',
  ${s("step")} interval check (${s("step")} > interval '0'),
  ${s("minNotice")} interval not null default interval '0',
  ${s("holdFor")} interval not null default interval '10 minutes' check (${s("holdFor")} > interval '0'),
  ${s("reminderOffsets")} integer[] not null default '{1440}',
  ${s("horizon")} interval check (${s("horizon")} > interval '0'),
  ${s("maxParty")} integer not null default 1 check (${s("maxParty")} between 1 and 1000),
  ${s("active")} boolean not null default true,
  ${s("createdAt")} timestamptz not null default now()
);
alter table ${p.services} add column if not exists ${s("horizon")} interval check (${s("horizon")} > interval '0');
alter table ${p.services} add column if not exists ${s("maxParty")} integer not null default 1 check (${s("maxParty")} between 1 and 1000);
${lockTable(p.services, { read: true })}
create index if not exists ${sqlIdent(`${ctx.tableName("services").name}_tenant_idx`)} on ${p.services} (${s("tenant")});
${renderPolicy(makePolicy({ table: p.services, name: ctx.naming.rename("booking_services_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(s("tenant"), p.read)} or ${ctx.scope.check(s("tenant"), p.create)}` }), { target: p.services })}
create table if not exists ${p.bookings} (
  ${b("id")} uuid primary key default gen_random_uuid(),
  ${b("tenant")} ${ctx.idType} not null,
  ${b("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${b("service")} uuid not null references ${p.services} (${s("id")}) on delete restrict,
  ${b("seat")} integer not null default 1 check (${b("seat")} >= 1),
  ${b("during")} tstzrange not null check (not isempty(${b("during")})),
  ${b("blocked")} tstzrange not null,
  ${b("status")} text not null default 'hold' check (${b("status")} in ('hold', 'confirmed', 'cancelled')),
  ${b("holdExpiresAt")} timestamptz,
  ${b("customerName")} text,
  ${b("customerEmail")} text,
  ${b("customerUser")} uuid,
  ${b("notes")} text,
  ${b("accessHash")} text unique,
  ${b("calendarEvent")} uuid,
  ${b("createdBy")} uuid,
  ${b("createdAt")} timestamptz not null default now(),
  ${b("updatedAt")} timestamptz not null default now(),
  ${b("cancelledAt")} timestamptz,
  ${b("cancelReason")} text,
  ${b("partySize")} integer not null default 1 check (${b("partySize")} between 1 and 1000),
  ${b("awaiting")} text check (${b("awaiting")} in ('approval', 'deposit', 'offer')),
  ${b("noShowAt")} timestamptz,${ctx.has("bookings", "archivedAt") ? `\n  ${b("archivedAt")} timestamptz,` : ""}
  check (${b("blocked")} @> ${b("during")}),
  check ((${b("status")} = 'hold') = (${b("holdExpiresAt")} is not null)),
  constraint ${ctx.naming.rename("bookings_no_overlap_excl")} exclude using gist (
    ${b("resource")} with =,
    ${b("seat")} with =,
    ${b("blocked")} with &&
  ) where (${b("status")} <> 'cancelled')
);
alter table ${p.bookings} add column if not exists ${b("partySize")} integer not null default 1 check (${b("partySize")} between 1 and 1000);
alter table ${p.bookings} add column if not exists ${b("awaiting")} text check (${b("awaiting")} in ('approval', 'deposit', 'offer'));
alter table ${p.bookings} add column if not exists ${b("noShowAt")} timestamptz;
create index if not exists ${ctx.naming.rename("bookings_tenant_during_idx")} on ${p.bookings} using gist (${b("tenant")}, ${b("during")});
create index if not exists ${ctx.naming.rename("bookings_resource_idx")} on ${p.bookings} (${b("resource")});
create index if not exists ${ctx.naming.rename("bookings_service_idx")} on ${p.bookings} (${b("service")});
create index if not exists ${ctx.naming.rename("bookings_hold_idx")} on ${p.bookings} (${b("holdExpiresAt")}) where ${b("status")} = 'hold';
${lockTable(p.bookings, { read: true })}
${renderPolicy(makePolicy({ table: p.bookings, name: ctx.naming.rename("bookings_read"), command: "select", roles: ["authenticated"], using: guestOr(`${ctx.scope.check(b("tenant"), p.read)} or ${b("customerUser")} = (select auth.uid())`, [ctx.scope.guest(b("tenant"), "'booking'", `${b("id")}::text`, "read")]) }), { target: p.bookings })}
${capacityTables(p)}
${recurringOn(ctx) ? seriesTables(p) : ""}`;
}

function setup(p: Parts): string {
  const { ctx, r, av, x, s } = p;
  const fn = (name: string) => ctx.fn(name);

  const resourceFields: readonly (readonly [string, string, string])[] = [
    ["name", r("name"), "v_item ->> 'name'"],
    ["kind", r("kind"), "v_item ->> 'kind'"],
    ["capacity", r("capacity"), "(v_item ->> 'capacity')::integer"],
    ["tz", r("tz"), "v_item ->> 'tz'"],
    ["active", r("active"), "(v_item ->> 'active')::boolean"],
    ...(ctx.has("resources", "calendar")
      ? [
          [
            "calendarId",
            r("calendar"),
            "nullif(v_item ->> 'calendarId', '')::uuid",
          ] as const,
        ]
      : []),
    ...(ctx.has("resources", "host")
      ? [
          [
            "hostUserId",
            r("host"),
            "nullif(v_item ->> 'hostUserId', '')::uuid",
          ] as const,
        ]
      : []),
    ...(ctx.has("resources", "checkBusy")
      ? [
          [
            "checkBusy",
            r("checkBusy"),
            "(v_item ->> 'checkBusy')::boolean",
          ] as const,
        ]
      : []),
  ];

  const serviceFields: readonly (readonly [string, string, string])[] = [
    ["name", s("name"), "v_item ->> 'name'"],
    ["duration", s("duration"), "(v_item ->> 'duration')::interval"],
    [
      "bufferBefore",
      s("bufferBefore"),
      "(v_item ->> 'bufferBefore')::interval",
    ],
    ["bufferAfter", s("bufferAfter"), "(v_item ->> 'bufferAfter')::interval"],
    [
      "resourceKinds",
      s("resourceKinds"),
      "array(select jsonb_array_elements_text(v_item -> 'resourceKinds'))",
    ],
    ["step", s("step"), "nullif(v_item ->> 'step', '')::interval"],
    ["minNotice", s("minNotice"), "(v_item ->> 'minNotice')::interval"],
    ["holdFor", s("holdFor"), "(v_item ->> 'holdFor')::interval"],
    ["horizon", s("horizon"), "nullif(v_item ->> 'horizon', '')::interval"],
    ["maxParty", s("maxParty"), "(v_item ->> 'maxParty')::integer"],
    ["active", s("active"), "(v_item ->> 'active')::boolean"],
    ...(ctx.has("services", "reminderOffsets")
      ? [
          [
            "reminderOffsets",
            s("reminderOffsets"),
            "array(select jsonb_array_elements_text(v_item -> 'reminderOffsets')::integer)",
          ] as const,
        ]
      : []),
  ];

  const defaultOf = (column: string): string =>
    ({
      [r("kind")]: "'staff'",
      [r("capacity")]: "1",
      [r("tz")]: "'UTC'",
      [r("active")]: "true",
      [r("checkBusy")]: "false",
      [s("bufferBefore")]: "interval '0'",
      [s("bufferAfter")]: "interval '0'",
      [s("resourceKinds")]: "'{}'::text[]",
      [s("minNotice")]: "interval '0'",
      [s("holdFor")]: "interval '10 minutes'",
      [s("maxParty")]: "1",
      [s("active")]: "true",
      [s("reminderOffsets")]: "'{1440}'::integer[]",
    })[column] ?? "null";

  const upsert = (
    table: string,
    id: string,
    tenantCol: string,
    fields: readonly (readonly [string, string, string])[],
  ) => `if v_id is null then
    insert into ${table} (${tenantCol}, ${fields.map(([, column]) => column).join(", ")})
    values (v_tenant, ${fields.map(([key, column, value]) => `case when v_item ? '${key}' then ${value} else ${defaultOf(column)} end`).join(", ")})
    returning ${id} into v_id;
  else
    ${requireTouched(
      `update ${table} set ${fields.map(([key, column, value]) => `${column} = case when v_item ? '${key}' then ${value} else ${column} end`).join(", ")}
    where ${id} = v_id and ${tenantCol} = v_tenant;`,
      fail("BOOKING_NOT_FOUND", "not found", "P0002"),
      4,
    )}
  end if;`;

  return `
create or replace function ${fn("upsert_booking_resource")}(tenant ${ctx.idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_booking_resource.item, '{}'::jsonb);
  v_tenant ${ctx.idType} := upsert_booking_resource.tenant;
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
begin
  if not ${allowed(p.scope, "v_tenant", p.manage)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to manage bookings")}
  end if;
  if v_item ? 'tz' and not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = v_item ->> 'tz') then
    ${fail("BOOKING_TZ_INVALID", "tz must be an IANA time zone", "22023")}
  end if;
  ${upsert(p.resources, r("id"), r("tenant"), resourceFields)}
  return jsonb_build_object('id', v_id);
end;
$$;
${userGrant(`${fn("upsert_booking_resource")}(${ctx.idType}, jsonb)`)}

-- Replaces a resource's weekly hours with source.hours: { weekday (1 is
-- Monday), start, end } in the resource's time zone.
create or replace function ${fn("set_booking_availability")}(resource uuid, source jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_count integer;
begin
  ${loadRecord(`select ${r("tenant")} into v_tenant from ${p.resources} where ${r("id")} = set_booking_availability.resource;`, resourceMissing, seen(p, "v_tenant", resourceMissing))}
  if not ${allowed(p.scope, "v_tenant", p.manage)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to manage bookings")}
  end if;
  delete from ${p.availability} where ${av("resource")} = set_booking_availability.resource;
  insert into ${p.availability} (${av("tenant")}, ${av("resource")}, ${av("weekday")}, ${av("startsAt")}, ${av("endsAt")})
  select v_tenant, set_booking_availability.resource, (h ->> 'weekday')::smallint, (h ->> 'start')::time, (h ->> 'end')::time
  from jsonb_array_elements(coalesce(set_booking_availability.source -> 'hours', '[]'::jsonb)) h;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${userGrant(`${fn("set_booking_availability")}(uuid, jsonb)`)}

-- Closes a resource for a range (a holiday, a meeting), or opens it outside
-- its weekly hours with available = true.
create or replace function ${fn("create_booking_exception")}(resource uuid, starts_at timestamptz, ends_at timestamptz, available boolean, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_id uuid;
begin
  ${loadRecord(`select ${r("tenant")} into v_tenant from ${p.resources} where ${r("id")} = create_booking_exception.resource;`, resourceMissing, seen(p, "v_tenant", resourceMissing))}
  if not ${allowed(p.scope, "v_tenant", p.manage)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to manage bookings")}
  end if;
  if create_booking_exception.ends_at is null or create_booking_exception.starts_at is null or create_booking_exception.ends_at <= create_booking_exception.starts_at then
    ${fail("BOOKING_RANGE_INVALID", "an exception needs a start before its end", "22023")}
  end if;
  insert into ${p.exceptions} (${x("tenant")}, ${x("resource")}, ${x("during")}, ${x("available")}, ${x("reason")})
  values (v_tenant, create_booking_exception.resource, tstzrange(create_booking_exception.starts_at, create_booking_exception.ends_at), coalesce(create_booking_exception.available, false), create_booking_exception.reason)
  returning ${x("id")} into v_id;
  return jsonb_build_object('id', v_id);
end;
$$;
${userGrant(`${fn("create_booking_exception")}(uuid, timestamptz, timestamptz, boolean, text)`)}

create or replace function ${fn("delete_booking_exception")}(exception_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
begin
  ${loadRecord(`select ${x("tenant")} into v_tenant from ${p.exceptions} where ${x("id")} = delete_booking_exception.exception_id;`, "return false;", seen(p, "v_tenant", "return false;", true))}
  if not ${allowed(p.scope, "v_tenant", p.manage)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to manage bookings")}
  end if;
  delete from ${p.exceptions} where ${x("id")} = delete_booking_exception.exception_id;
  return true;
end;
$$;
${userGrant(`${fn("delete_booking_exception")}(uuid)`)}

create or replace function ${fn("upsert_booking_service")}(tenant ${ctx.idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_booking_service.item, '{}'::jsonb);
  v_tenant ${ctx.idType} := upsert_booking_service.tenant;
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
begin
  if not ${allowed(p.scope, "v_tenant", p.manage)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to manage bookings")}
  end if;
  ${upsert(p.services, s("id"), s("tenant"), serviceFields)}
  return jsonb_build_object('id', v_id);
end;
$$;
${userGrant(`${fn("upsert_booking_service")}(${ctx.idType}, jsonb)`)}
`;
}

function lifecycle(p: Parts): string {
  const { ctx, r, s, b, po, st } = p;
  const fn = (name: string) => ctx.fn(name);
  const holdJob = expireJob(p, "v_id", "v_expires");

  const enqueueHold =
    holdJob === ""
      ? ""
      : `if v_status = 'hold' then
    ${holdJob}
  end if;`;

  const bookingJson = (alias: string): string => bookingJsonOf(p, alias);

  const declareMirror = `v_calendar uuid;
  v_tz text;
  v_title text;
  v_event uuid;`;

  return `
-- Cancels holds whose time is up: all of them, or those of one resource that
-- overlap a range. Records booking.expired for each, voids an unpaid
-- deposit, expires a waitlist offer, and offers the freed slot to the
-- waitlist.
create or replace function ${fn("expire_booking_holds_in")}(resource uuid, during tstzrange)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${p.bookings}%rowtype;
  v_entry ${p.waitlist}%rowtype;
  v_count integer := 0;
begin
  for v_booking in
    update ${p.bookings} bk set ${b("status")} = 'cancelled', ${b("holdExpiresAt")} = null, ${b("awaiting")} = null, ${b("cancelledAt")} = now(), ${b("cancelReason")} = 'expired', ${b("updatedAt")} = now()
    where bk.${b("status")} = 'hold' and bk.${b("holdExpiresAt")} <= now()
      and (expire_booking_holds_in.resource is null or bk.${b("resource")} = expire_booking_holds_in.resource)
      and (expire_booking_holds_in.during is null or bk.${b("blocked")} && expire_booking_holds_in.during)
    returning bk.*
  loop
    v_count := v_count + 1;
    ${record(p, "booking.expired", `v_booking.${b("id")}`, `v_booking.${b("tenant")}`)}
    ${voidDeposit(p)}
    ${endOffer(p, "expired")}
    perform ${fn("offer_booking_slot")}(v_booking.${b("service")}, v_booking.${b("resource")}, lower(v_booking.${b("during")}));
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_booking_holds_in")}(uuid, tstzrange)`)}

create or replace function ${fn("expire_booking_holds")}()
returns integer
language sql
security definer
set search_path = ''
as $$
  select ${fn("expire_booking_holds_in")}(null, null)
$$;
${serviceGrant(`${fn("expire_booking_holds")}()`)}

-- Places a booking for a party on free seats: its resource's first, then
-- those of the linked resources booking_slots combined for it. The slot must
-- be one booking_slots returns; the exclusion constraints settle a race
-- between two callers, and a lost race tries the seats again. Unless a
-- manager confirms, the service's policy decides what the booking waits for:
-- a deposit (a hold for unpaid_hold_for), approval (a hold until the start,
-- for a manual policy or past auto_confirm_bps of the seats), or nothing.
-- hold_until places a waitlist offer: a hold awaiting its claim.
drop function if exists ${fn("place_booking")}(uuid, uuid, timestamptz, jsonb, boolean, uuid);
create or replace function ${fn("place_booking")}(service uuid, resource uuid, starts_at timestamptz, customer jsonb, confirm boolean, customer_user uuid, party integer default 1, hold_until timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_customer jsonb := coalesce(place_booking.customer, '{}'::jsonb);
  v_party integer := coalesce(place_booking.party, 1);
  v_service ${p.services}%rowtype;
  v_policy ${p.policies}%rowtype;
  v_charge ${p.charges}%rowtype;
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
  v_booking ${p.bookings}%rowtype;
  ${declareMirror}
begin
  ${loadRecordUnguarded(`select * into v_service from ${p.services} sv where sv.${s("id")} = place_booking.service and sv.${s("active")};`, fail("BOOKING_SERVICE_NOT_FOUND", "service not found", "P0002"), "service caller")}
  ${loadRecordUnguarded(
    `select rs.${r("capacity")} into v_capacity from ${p.resources} rs
    where rs.${r("id")} = place_booking.resource and rs.${r("tenant")} = v_service.${s("tenant")} and rs.${r("active")};`,
    fail("BOOKING_RESOURCE_NOT_FOUND", "resource not found", "P0002"),
    "service caller",
  )}
  if v_party < 1 or v_party > v_service.${s("maxParty")} then
    ${fail("BOOKING_PARTY_INVALID", "the party is larger than the service allows", "22023")}
  end if;
  v_during := tstzrange(place_booking.starts_at, place_booking.starts_at + v_service.${s("duration")});
  v_blocked := tstzrange(place_booking.starts_at - v_service.${s("bufferBefore")}, upper(v_during) + v_service.${s("bufferAfter")});
  ${p.ctx.hook("before_booking_reserve", [
    [ctx.idType, `v_service.${s("tenant")}`],
    ["uuid", "place_booking.service"],
    ["uuid", "place_booking.resource"],
    ["tstzrange", "v_during"],
    ["jsonb", "v_customer"],
  ])}
  perform ${fn("expire_booking_holds_in")}(place_booking.resource, v_blocked);
  ${loadRecordUnguarded(
    `select t.combined into v_combined
  from ${fn("booking_slots")}(place_booking.service, place_booking.starts_at, upper(v_during), null, place_booking.resource, v_party) t
  where t.starts_at = place_booking.starts_at;`,
    fail("BOOKING_SLOT_UNAVAILABLE", "that time is not an open slot", "23P01"),
    "service caller",
  )}
  select * into v_policy from ${p.policies} x where x.${po("service")} = place_booking.service;
  if place_booking.hold_until is not null then
    v_status := 'hold';
    v_awaiting := 'offer';
    v_expires := place_booking.hold_until;
  elsif coalesce(place_booking.confirm, false) and ${allowed(p.scope, `v_service.${s("tenant")}`, p.manage)} then
    v_status := 'confirmed';
  else
    if v_policy.${po("depositAmount")} > 0 then
      v_awaiting := 'deposit';
    elsif v_policy.${po("confirmation")} = 'manual' then
      v_awaiting := 'approval';
    elsif v_policy.${po("autoConfirmBps")} < 10000 then
      select sum(rs.${r("capacity")}), sum(cardinality(${fn("booking_free_seats")}(rs.${r("id")}, v_blocked))) into v_total, v_open
      from ${p.resources} rs where rs.${r("id")} = place_booking.resource or rs.${r("id")} = any (v_combined);
      if (v_total - v_open + v_party) * 10000 > v_policy.${po("autoConfirmBps")} * v_total then
        v_awaiting := 'approval';
      end if;
    end if;
    if v_awaiting = 'deposit' then
      v_status := 'hold';
      v_expires := least(now() + v_policy.${po("unpaidHoldFor")}, place_booking.starts_at);
    elsif v_awaiting = 'approval' then
      v_status := 'hold';
      v_expires := place_booking.starts_at;
    elsif coalesce(place_booking.confirm, false) then
      v_status := 'confirmed';
    else
      v_status := 'hold';
      v_expires := now() + v_service.${s("holdFor")};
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
      v_free := ${fn("booking_free_seats")}(place_booking.resource, v_blocked);
      if cardinality(v_free) = 0 then
        raise exception using errcode = 'exclusion_violation';
      end if;
      insert into ${p.bookings} (${b("tenant")}, ${b("resource")}, ${b("service")}, ${b("seat")}, ${b("partySize")}, ${b("awaiting")}, ${b("during")}, ${b("blocked")}, ${b("status")}, ${b("holdExpiresAt")}, ${b("customerName")}, ${b("customerEmail")}, ${b("customerUser")}${ctx.has("bookings", "notes") ? `, ${b("notes")}` : ""}, ${b("accessHash")}${ctx.has("bookings", "createdBy") ? `, ${b("createdBy")}` : ""})
      values (v_service.${s("tenant")}, place_booking.resource, place_booking.service, v_free[1], v_party, v_awaiting, v_during, v_blocked, ${ctx.cast("bookings", "status", "v_status")}, v_expires, v_customer ->> 'name', lower(v_customer ->> 'email'), place_booking.customer_user${ctx.has("bookings", "notes") ? ", v_customer ->> 'notes'" : ""}, ${sha256HexSql("convert_to(v_token, 'utf8')")}${ctx.has("bookings", "createdBy") ? ", auth.uid()" : ""})
      returning * into v_booking;
      v_need := v_party - 1;
      insert into ${p.seats} (${st("booking")}, ${st("tenant")}, ${st("resource")}, ${st("seat")}, ${st("blocked")})
      select v_booking.${b("id")}, v_booking.${b("tenant")}, place_booking.resource, f, v_blocked from unnest(v_free[2:v_party]) f;
      v_need := v_need - least(cardinality(v_free) - 1, v_need);
      foreach v_other in array coalesce(v_combined, '{}'::uuid[]) loop
        exit when v_need = 0;
        v_free := ${fn("booking_free_seats")}(v_other, v_blocked);
        insert into ${p.seats} (${st("booking")}, ${st("tenant")}, ${st("resource")}, ${st("seat")}, ${st("blocked")})
        select v_booking.${b("id")}, v_booking.${b("tenant")}, v_other, f, v_blocked from unnest(v_free[1:v_need]) f;
        v_need := v_need - least(cardinality(v_free), v_need);
      end loop;
      if v_need > 0 then
        raise exception using errcode = 'exclusion_violation';
      end if;
      v_id := v_booking.${b("id")};
      exit;
    exception when exclusion_violation then
      v_booking := null;
    end;
  end loop;
  if v_id is null then
    ${fail("BOOKING_SLOT_UNAVAILABLE", "that time was just taken", "23P01")}
  end if;${writeExtraColumns(p.bookings, p.extras, "v_customer", `x.${b("id")} = v_id`, "v_booking")}
  ${record(p, "booking.reserved", "v_id", `v_booking.${b("tenant")}`)}
  if v_awaiting = 'deposit' then
    ${addCharge(p, "deposit", `v_policy.${po("depositAmount")}`, `v_policy.${po("currency")}`)}
  end if;
  if v_status = 'confirmed' then
    ${calendarMirror(p, "confirm")}
    ${reminderMirror(p, "confirm")}
    ${record(p, "booking.confirmed", "v_id", `v_booking.${b("tenant")}`)}
    ${p.ctx.hook("after_booking_confirm", [["uuid", "v_id"]])}
  end if;
  ${enqueueHold}
  ${p.ctx.hook("after_booking_reserve", [["uuid", "v_id"]])}
  return ${bookingJson("v_booking")} || jsonb_build_object('accessToken', v_token);
end;
$$;
${serviceGrant(`${fn("place_booking")}(uuid, uuid, timestamptz, jsonb, boolean, uuid, integer, timestamptz)`)}

-- A member books for themself (customer.userId is ignored), or a manager
-- books for anyone. confirm skips the hold, unless the service's policy asks
-- a member's booking for a deposit or approval. party is the seats it takes.
drop function if exists ${fn("hold_booking")}(uuid, uuid, timestamptz, jsonb, boolean);
create or replace function ${fn("hold_booking")}(service uuid, resource uuid, starts_at timestamptz, customer jsonb, confirm boolean default false, party integer default 1)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_customer jsonb := coalesce(hold_booking.customer, '{}'::jsonb);
  v_user uuid := auth.uid();
begin
  ${loadRecord(`select ${s("tenant")} into v_tenant from ${p.services} where ${s("id")} = hold_booking.service;`, serviceMissing, seen(p, "v_tenant", serviceMissing))}
  if ${allowed(p.scope, "v_tenant", p.manage)} then
    v_user := coalesce(nullif(v_customer ->> 'userId', '')::uuid, v_user);
  elsif not ${allowed(p.scope, "v_tenant", p.create)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to book")}
  else
    v_customer := v_customer || jsonb_build_object('email', coalesce(v_customer ->> 'email', auth.email()));
  end if;
  return ${fn("place_booking")}(hold_booking.service, hold_booking.resource, hold_booking.starts_at, v_customer, hold_booking.confirm, v_user, hold_booking.party);
end;
$$;
${userGrant(`${fn("hold_booking")}(uuid, uuid, timestamptz, jsonb, boolean, integer)`)}

-- Confirms or cancels a booking: a manager, the customer, or the holder of
-- its access token (public functions pass it). Only a manager confirms a
-- hold that waits for a deposit, approval or a waitlist claim. A customer's
-- cancel of a confirmed booking inside the policy's cancel window is refused
-- (late_cancel 'refuse') or adds the late-cancel fee as a due charge. A
-- cancel offers the freed seats to the waitlist.
create or replace function ${fn("change_booking")}(booking uuid, to_status text, reason text, access_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${p.bookings}%rowtype;
  v_policy ${p.policies}%rowtype;
  v_charge ${p.charges}%rowtype;
  v_entry ${p.waitlist}%rowtype;
  v_id uuid := change_booking.booking;
  v_manager boolean;
  v_late boolean := false;
  ${declareMirror}
begin
  ${loadRecord(
    `select * into v_booking from ${p.bookings} bk where bk.${b("id")} = v_id for update;`,
    fail("BOOKING_NOT_FOUND", "booking not found", "P0002"),
    `if not (
    ${allowed(p.scope, `v_booking.${b("tenant")}`, p.manage)}
    or (change_booking.access_token is not null and v_booking.${b("accessHash")} = ${sha256HexSql("convert_to(change_booking.access_token, 'utf8')")})
    or (change_booking.access_token is null and coalesce(v_booking.${b("customerUser")} = auth.uid(), false) and ${allowed(p.scope, `v_booking.${b("tenant")}`, p.create)})
  ) then
    ${fail("BOOKING_FORBIDDEN", "not allowed to change this booking")}
  end if;`,
  )}
  v_manager := coalesce(${allowed(p.scope, `v_booking.${b("tenant")}`, p.manage)}, false);
  if change_booking.to_status = 'confirmed' then
    if v_booking.${b("status")} = 'confirmed' then
      return ${bookingJson("v_booking")};
    end if;
    if v_booking.${b("status")} <> 'hold' or v_booking.${b("holdExpiresAt")} <= now() then
      ${fail("BOOKING_HOLD_EXPIRED", "the hold has expired or was cancelled", "22023")}
    end if;
    if v_booking.${b("awaiting")} is not null and not v_manager then
      if v_booking.${b("awaiting")} = 'deposit' then
        ${conflict("BOOKING_DEPOSIT_DUE", "the booking waits for its deposit")}
      elsif v_booking.${b("awaiting")} = 'approval' then
        ${conflict("BOOKING_APPROVAL_REQUIRED", "the booking waits for approval")}
      else
        ${conflict("BOOKING_OFFER_UNCLAIMED", "claim the waitlist offer to confirm it")}
      end if;
    end if;
    if v_booking.${b("awaiting")} = 'offer' then
      update ${p.waitlist} x set ${p.w("status")} = 'claimed', ${p.w("offerHash")} = null, ${p.w("updatedAt")} = now()
      where x.${p.w("booking")} = v_id and x.${p.w("status")} = 'offered';
    end if;
    update ${p.bookings} bk set ${b("status")} = 'confirmed', ${b("holdExpiresAt")} = null, ${b("awaiting")} = null, ${b("updatedAt")} = now()
    where bk.${b("id")} = v_id returning * into v_booking;
    ${calendarMirror(p, "confirm")}
    ${reminderMirror(p, "confirm")}
    ${record(p, "booking.confirmed", "v_id", `v_booking.${b("tenant")}`)}
    ${p.ctx.hook("after_booking_confirm", [["uuid", "v_id"]])}
  elsif change_booking.to_status = 'cancelled' then
    if v_booking.${b("status")} = 'cancelled' then
      return ${bookingJson("v_booking")};
    end if;
    select * into v_policy from ${p.policies} x where x.${po("service")} = v_booking.${b("service")};
    if not v_manager and v_booking.${b("status")} = 'confirmed' and v_policy.${po("cancelWindow")} > interval '0'
      and now() > lower(v_booking.${b("during")}) - v_policy.${po("cancelWindow")} then
      if v_policy.${po("lateCancel")} = 'refuse' then
        ${conflict("BOOKING_CANCEL_TOO_LATE", "the booking can no longer be cancelled")}
      end if;
      v_late := true;
    end if;
    update ${p.bookings} bk set ${b("status")} = 'cancelled', ${b("holdExpiresAt")} = null, ${b("awaiting")} = null, ${b("cancelledAt")} = now(), ${b("cancelReason")} = change_booking.reason, ${b("updatedAt")} = now()
    where bk.${b("id")} = v_id returning * into v_booking;
    ${voidDeposit(p)}
    if v_late and v_policy.${po("lateCancelFee")} > 0 then
      ${addCharge(p, "late_cancel", `v_policy.${po("lateCancelFee")}`, `v_policy.${po("currency")}`)}
    end if;
    ${endOffer(p, "withdrawn")}
    ${calendarMirror(p, "cancel")}
    ${reminderMirror(p, "cancel")}
    ${record(p, "booking.cancelled", "v_id", `v_booking.${b("tenant")}`)}
    ${p.ctx.hook("after_booking_cancel", [["uuid", "v_id"]])}
    perform ${fn("offer_booking_slot")}(v_booking.${b("service")}, v_booking.${b("resource")}, lower(v_booking.${b("during")}));
  else
    ${fail("BOOKING_STATUS_INVALID", "change a booking to confirmed or cancelled", "22023")}
  end if;
  return ${bookingJson("v_booking")};
end;
$$;
${serviceGrant(`${fn("change_booking")}(uuid, text, text, text)`)}

create or replace function ${fn("confirm_booking")}(booking uuid)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select ${fn("change_booking")}(confirm_booking.booking, 'confirmed', null, null)
$$;
${userGrant(`${fn("confirm_booking")}(uuid)`)}

create or replace function ${fn("cancel_booking")}(booking uuid, reason text default null)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select ${fn("change_booking")}(cancel_booking.booking, 'cancelled', cancel_booking.reason, null)
$$;
${userGrant(`${fn("cancel_booking")}(uuid, text)`)}

-- The bookings that overlap [range_start, range_end), as the caller: the
-- table's policy shows a tenant's bookings to readers and a customer their own.
create or replace function ${fn("list_bookings")}(tenant ${ctx.idType}, range_start timestamptz, range_end timestamptz, resource uuid default null, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${bookingJson("bk")} order by lower(bk.${b("during")}), bk.${b("id")}), '[]'::jsonb)
  from ${p.bookings} bk
  where bk.${b("tenant")} = list_bookings.tenant
    and bk.${b("during")} && tstzrange(list_bookings.range_start, list_bookings.range_end)
    and (list_bookings.resource is null or bk.${b("resource")} = list_bookings.resource)${ctx.has("bookings", "archivedAt") ? `\n    and (list_bookings.include_archived or bk.${b("archivedAt")} is null)` : ""}
$$;
${userGrant(`${fn("list_bookings")}(${ctx.idType}, timestamptz, timestamptz, uuid, boolean)`)}
${archive.archiveFunctions(p)}`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const perms = moduleOperations("bookings");

  const p: Parts = {
    scope: ctx.scope,
    ctx,
    r: (column) => ctx.col("resources", column),
    av: (column) => ctx.col("availability", column),
    x: (column) => ctx.col("exceptions", column),
    s: (column) => ctx.col("services", column),
    b: (column) => ctx.col("bookings", column),
    resources: ctx.table("resources"),
    availability: ctx.table("availability"),
    exceptions: ctx.table("exceptions"),
    services: ctx.table("services"),
    bookings: ctx.table("bookings"),
    st: (column) => ctx.col("seats", column),
    seats: ctx.table("seats"),
    lk: (column) => ctx.col("links", column),
    links: ctx.table("links"),
    po: (column) => ctx.col("policies", column),
    policies: ctx.table("policies"),
    ch: (column) => ctx.col("charges", column),
    charges: ctx.table("charges"),
    w: (column) => ctx.col("waitlist", column),
    waitlist: ctx.table("waitlist"),
    manage: ctx.permission("manage", perms.manage),
    create: ctx.permission("create", perms.create),
    read: ctx.permission("read", perms.read),
    extras: ctx.extraColumns("bookings", [
      "id",
      "seat",
      "party_size",
      "awaiting",
      "no_show_at",
      "status",
      "notes",
      "name",
      "email",
      "fields",
    ]),
  };

  return `${schemaPreamble(ctx)}
${tables(p)}${pencilTables(p)}${customerEmailChecks(ctx)}
${seatFunctions(p)}${setup(p)}${slots(p)}${lifecycle(p)}${capacityFunctions(p)}${pencilFunctions(p)}${catalogLists(p)}${customerList(p)}${bookingPages(p)}${publicBooking(p)}${recurringOn(ctx) ? seriesFunctions(p) : ""}${bookWithReminder(ctx)}`;
}

export const BOOKINGS: BlockSqlDefinition = {
  contributes: BOOKINGS_CONTRIBUTES,
  name: "bookings",
  scopes: ["tenant"],
  title: "Bookings",
  description:
    "Bookable resources with weekly hours and exceptions, services with durations and buffers, and bookings that a gist exclusion constraint (btree_gist) keeps from overlapping per seat. Parties take several seats and combine linked resources; a policy per service sets confirmation, deposits, a cancel window and fees; a waitlist offers freed slots. Holds expire; recurring series book every occurrence; a share link opens public booking; confirmed bookings mirror into the calendar and reminders.",
  requires: ["memberships", "permissions", "recurrence"],
  integrates: [
    "queue",
    "share-links",
    "rate-limit",
    "calendar",
    "reminders",
    "outbox",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  upgrades: [customerEmailUpgrade, autoConfirmBpsUpgrade],
  names: NAMES,
  contract,
  build,
};
