import type { BookingsEvents } from "../../blocks/bookings/events.ts";
import type {
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlTableSpec,
} from "../context.ts";
import type { Parts } from "./bookings-public.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  conflict,
  fail,
  lockTable,
  serviceGrant,
  sha256HexSql,
  userGrant,
} from "../shared.ts";
import { allowed, bookingJson, live } from "./bookings-public.ts";

/** The queue a hold enqueues to expire itself once `hold_expires_at` passes. */
const BOOKING_EXPIRE_QUEUE = "bookings.expire-holds";

const CHARGE_PAYLOAD = [
  "organizationId",
  "id",
  "resourceId",
  "serviceId",
  "chargeId",
  "kind",
  "amount",
  "currency",
] as const;

const ENTRY_PAYLOAD = [
  "organizationId",
  "id",
  "serviceId",
  "startsAt",
  "bookingId",
] as const;

type CapacityEventType =
  | "booking.charge_added"
  | "booking.charge_paid"
  | "booking.charge_waived"
  | "booking.no_show_recorded"
  | "booking_waitlist_entry.created"
  | "booking_waitlist_entry.offered"
  | "booking_waitlist_entry.claimed"
  | "booking_waitlist_entry.expired"
  | "booking_waitlist_entry.withdrawn";

/** The events the capacity, policy and waitlist functions record. */
export const CAPACITY_EVENTS: Pick<
  BlockSqlEvents<BookingsEvents>,
  CapacityEventType
> = {
  "booking.charge_added": { subject: "bookings", payload: CHARGE_PAYLOAD },
  "booking.charge_paid": { subject: "bookings", payload: CHARGE_PAYLOAD },
  "booking.charge_waived": { subject: "bookings", payload: CHARGE_PAYLOAD },
  "booking.no_show_recorded": {
    subject: "bookings",
    payload: ["organizationId", "id", "resourceId", "serviceId"],
  },
  "booking_waitlist_entry.created": {
    subject: "booking-waitlist-entries",
    payload: ENTRY_PAYLOAD,
  },
  "booking_waitlist_entry.offered": {
    subject: "booking-waitlist-entries",
    payload: ENTRY_PAYLOAD,
  },
  "booking_waitlist_entry.claimed": {
    subject: "booking-waitlist-entries",
    payload: ENTRY_PAYLOAD,
  },
  "booking_waitlist_entry.expired": {
    subject: "booking-waitlist-entries",
    payload: ENTRY_PAYLOAD,
  },
  "booking_waitlist_entry.withdrawn": {
    subject: "booking-waitlist-entries",
    payload: ENTRY_PAYLOAD,
  },
};

/** The tables of seats, links, policies, charges and the waitlist. */
export const CAPACITY_TABLES: Readonly<Record<string, BlockSqlTableSpec>> = {
  seats: {
    name: "booking_seats",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      booking: "booking_id",
      tenant: "tenant_id",
      resource: "resource_id",
      seat: "seat",
      blocked: "blocked",
      live: "live",
    },
  },
  links: {
    name: "booking_resource_links",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      tenant: "tenant_id",
      resource: "resource_id",
      linked: "linked_id",
      createdAt: "created_at",
    },
  },
  policies: {
    name: "booking_policies",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      service: "service_id",
      tenant: "tenant_id",
      confirmation: "confirmation",
      autoConfirmPercent: "auto_confirm_percent",
      depositAmount: "deposit_amount",
      currency: "currency",
      unpaidHoldFor: "unpaid_hold_for",
      cancelWindow: "cancel_window",
      lateCancel: "late_cancel",
      lateCancelFee: "late_cancel_fee",
      noShowFee: "no_show_fee",
      waitlist: "waitlist",
      offerFor: "offer_for",
      waitlistLock: "waitlist_lock",
      updatedAt: "updated_at",
    },
  },
  charges: {
    name: "booking_charges",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      id: "id",
      tenant: "tenant_id",
      booking: "booking_id",
      kind: "kind",
      amount: "amount",
      currency: "currency",
      status: "status",
      reference: "reference",
      createdAt: "created_at",
      settledAt: "settled_at",
    },
  },
  waitlist: {
    name: "booking_waitlist_entries",
    app: {},
    lifecycle: { tenant: "tenant", user: "customerUser", export: true },
    columns: {
      id: "id",
      tenant: "tenant_id",
      service: "service_id",
      resource: "resource_id",
      startsAt: "starts_at",
      partySize: "party_size",
      customerName: "customer_name",
      customerEmail: "customer_email",
      customerUser: "customer_id",
      status: "status",
      offerHash: "offer_hash",
      offerExpiresAt: "offer_expires_at",
      booking: "booking_id",
      createdAt: "created_at",
      updatedAt: "updated_at",
    },
  },
};

/** The policy a service has without a row: the block's behavior before policies. */
const POLICY_DEFAULTS = `jsonb_build_object('confirmation', 'auto', 'autoConfirmPercent', 100, 'depositAmount', 0, 'currency', null, 'unpaidHoldFor', '24:00:00', 'cancelWindow', '00:00:00', 'lateCancel', 'fee', 'lateCancelFee', 0, 'noShowFee', 0, 'waitlist', false, 'offerFor', '02:00:00', 'waitlistLock', '01:00:00')`;

/**
 * The tables and the trigger that keeps every booking's first seat in
 * `booking_seats`.
 */
export function capacityTables(p: Parts): string {
  const { ctx, r, s, b, st, lk, po, ch, w } = p;
  const fn = (name: string): string => ctx.fn(name);

  const index = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const readable = (column: string): string =>
    `${ctx.scope.check(column, p.read)} or ${ctx.scope.check(column, p.create)}`;

  return `
-- Every seat a live booking takes: its first seat (the booking's own resource
-- and seat, kept here by a trigger) and, for a party, the others, on its
-- resource or on the linked resources it combines with. The exclusion
-- constraint keeps two bookings off one seat at once.
create table if not exists ${p.seats} (
  ${st("booking")} uuid not null references ${p.bookings} (${b("id")}) on delete cascade,
  ${st("tenant")} ${ctx.idType} not null,
  ${st("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${st("seat")} integer not null check (${st("seat")} >= 1),
  ${st("blocked")} tstzrange not null,
  ${st("live")} boolean not null default true,
  primary key (${st("booking")}, ${st("resource")}, ${st("seat")}),
  constraint ${ctx.naming.rename("booking_seats_no_overlap_excl")} exclude using gist (
    ${st("resource")} with =,
    ${st("seat")} with =,
    ${st("blocked")} with &&
  ) where (${st("live")})
);
create index if not exists ${index("seats", "tenant_idx")} on ${p.seats} (${st("tenant")});
create index if not exists ${index("seats", "resource_idx")} on ${p.seats} (${st("resource")});
${lockTable(p.seats, { read: true })}
${renderPolicy(makePolicy({ table: p.seats, name: ctx.naming.rename("booking_seats_read"), command: "select", roles: ["authenticated"], using: readable(st("tenant")) }), { target: p.seats })}

create or replace function ${fn("sync_booking_seats")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    insert into ${p.seats} (${st("booking")}, ${st("tenant")}, ${st("resource")}, ${st("seat")}, ${st("blocked")}, ${st("live")})
    values (new.${b("id")}, new.${b("tenant")}, new.${b("resource")}, new.${b("seat")}, new.${b("blocked")}, new.${b("status")} <> 'cancelled');
    return null;
  end if;
  if new.${b("resource")} <> old.${b("resource")} or new.${b("seat")} <> old.${b("seat")} then
    update ${p.seats} x set ${st("resource")} = new.${b("resource")}, ${st("seat")} = new.${b("seat")}
    where x.${st("booking")} = new.${b("id")} and x.${st("resource")} = old.${b("resource")} and x.${st("seat")} = old.${b("seat")};
  end if;
  update ${p.seats} x set ${st("blocked")} = new.${b("blocked")}, ${st("live")} = new.${b("status")} <> 'cancelled'
  where x.${st("booking")} = new.${b("id")}
    and (x.${st("blocked")} <> new.${b("blocked")} or x.${st("live")} <> (new.${b("status")} <> 'cancelled'));
  return null;
end;
$$;
revoke all on function ${fn("sync_booking_seats")}() from public, anon, authenticated;
drop trigger if exists ${ctx.trigger("bookings_sync_seats")} on ${p.bookings};
create trigger ${ctx.trigger("bookings_sync_seats")}
after insert or update of ${b("resource")}, ${b("seat")}, ${b("blocked")}, ${b("status")} on ${p.bookings}
for each row execute function ${fn("sync_booking_seats")}();

-- Resources that combine for a party one of them can't seat (the two halves
-- of an arena, tables pushed together). Each link is stored both ways.
create table if not exists ${p.links} (
  ${lk("tenant")} ${ctx.idType} not null,
  ${lk("resource")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${lk("linked")} uuid not null references ${p.resources} (${r("id")}) on delete cascade,
  ${lk("createdAt")} timestamptz not null default now(),
  primary key (${lk("resource")}, ${lk("linked")}),
  check (${lk("resource")} <> ${lk("linked")})
);
create index if not exists ${index("links", "tenant_idx")} on ${p.links} (${lk("tenant")});
create index if not exists ${index("links", "linked_idx")} on ${p.links} (${lk("linked")});
${lockTable(p.links, { read: true })}
${renderPolicy(makePolicy({ table: p.links, name: ctx.naming.rename("booking_resource_links_read"), command: "select", roles: ["authenticated"], using: readable(lk("tenant")) }), { target: p.links })}

-- How a service's bookings are confirmed, paid for and cancelled. Amounts are
-- in minor units of currency. A service without a row behaves as before:
-- bookings confirm, cost nothing and cancel any time.
create table if not exists ${p.policies} (
  ${po("service")} uuid primary key references ${p.services} (${s("id")}) on delete cascade,
  ${po("tenant")} ${ctx.idType} not null,
  ${po("confirmation")} text not null default 'auto' check (${po("confirmation")} in ('auto', 'manual')),
  ${po("autoConfirmPercent")} integer not null default 100 check (${po("autoConfirmPercent")} between 0 and 100),
  ${po("depositAmount")} bigint not null default 0 check (${po("depositAmount")} >= 0),
  ${po("currency")} text check (${po("currency")} ~ '^[A-Z]{3}$'),
  ${po("unpaidHoldFor")} interval not null default interval '24 hours' check (${po("unpaidHoldFor")} >= interval '1 hour' and ${po("unpaidHoldFor")} <= interval '72 hours'),
  ${po("cancelWindow")} interval not null default interval '0' check (${po("cancelWindow")} >= interval '0'),
  ${po("lateCancel")} text not null default 'fee' check (${po("lateCancel")} in ('refuse', 'fee')),
  ${po("lateCancelFee")} bigint not null default 0 check (${po("lateCancelFee")} >= 0),
  ${po("noShowFee")} bigint not null default 0 check (${po("noShowFee")} >= 0),
  ${po("waitlist")} boolean not null default false,
  ${po("offerFor")} interval not null default interval '2 hours' check (${po("offerFor")} > interval '0'),
  ${po("waitlistLock")} interval not null default interval '1 hour' check (${po("waitlistLock")} >= interval '0'),
  ${po("updatedAt")} timestamptz not null default now(),
  check (${po("currency")} is not null or (${po("depositAmount")} = 0 and ${po("lateCancelFee")} = 0 and ${po("noShowFee")} = 0))
);
create index if not exists ${index("policies", "tenant_idx")} on ${p.policies} (${po("tenant")});
${lockTable(p.policies, { read: true })}
${renderPolicy(makePolicy({ table: p.policies, name: ctx.naming.rename("booking_policies_read"), command: "select", roles: ["authenticated"], using: readable(po("tenant")) }), { target: p.policies })}

-- What a booking owes: a deposit, a late-cancel fee or a no-show fee. The
-- block records the amount and the event; the app charges it and settles it.
create table if not exists ${p.charges} (
  ${ch("id")} uuid primary key default gen_random_uuid(),
  ${ch("tenant")} ${ctx.idType} not null,
  ${ch("booking")} uuid not null references ${p.bookings} (${b("id")}) on delete cascade,
  ${ch("kind")} text not null check (${ch("kind")} in ('deposit', 'late_cancel', 'no_show')),
  ${ch("amount")} bigint not null check (${ch("amount")} > 0),
  ${ch("currency")} text not null check (${ch("currency")} ~ '^[A-Z]{3}$'),
  ${ch("status")} text not null default 'due' check (${ch("status")} in ('due', 'paid', 'waived', 'void')),
  ${ch("reference")} text,
  ${ch("createdAt")} timestamptz not null default now(),
  ${ch("settledAt")} timestamptz
);
create index if not exists ${index("charges", "tenant_idx")} on ${p.charges} (${ch("tenant")});
create index if not exists ${ctx.naming.rename("booking_charges_booking_idx")} on ${p.charges} (${ch("booking")});
${lockTable(p.charges, { read: true })}
${renderPolicy(makePolicy({ table: p.charges, name: ctx.naming.rename("booking_charges_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(ch("tenant"), p.read)} or exists (select 1 from ${p.bookings} bk where bk.${b("id")} = ${ch("booking")} and bk.${b("customerUser")} = (select auth.uid()))` }), { target: p.charges })}

-- Customers waiting for a full slot of a service. A freed seat goes to the
-- first entry it fits as a hold (an offer) that expires; the claim token makes
-- it a booking.
create table if not exists ${p.waitlist} (
  ${w("id")} uuid primary key default gen_random_uuid(),
  ${w("tenant")} ${ctx.idType} not null,
  ${w("service")} uuid not null references ${p.services} (${s("id")}) on delete cascade,
  ${w("resource")} uuid references ${p.resources} (${r("id")}) on delete cascade,
  ${w("startsAt")} timestamptz not null,
  ${w("partySize")} integer not null default 1 check (${w("partySize")} between 1 and 1000),
  ${w("customerName")} text,
  ${w("customerEmail")} text,
  ${w("customerUser")} uuid,
  ${w("status")} text not null default 'waiting' check (${w("status")} in ('waiting', 'offered', 'claimed', 'expired', 'withdrawn')),
  ${w("offerHash")} text unique,
  ${w("offerExpiresAt")} timestamptz,
  ${w("booking")} uuid references ${p.bookings} (${b("id")}) on delete set null,
  ${w("createdAt")} timestamptz not null default now(),
  ${w("updatedAt")} timestamptz not null default now(),
  check (${w("offerHash")} is null or ${w("status")} = 'offered')
);
create index if not exists ${index("waitlist", "tenant_idx")} on ${p.waitlist} (${w("tenant")});
create index if not exists ${index("waitlist", "slot_idx")} on ${p.waitlist} (${w("service")}, ${w("startsAt")}, ${w("createdAt")});
create index if not exists ${ctx.naming.rename("booking_waitlist_entries_booking_idx")} on ${p.waitlist} (${w("booking")});
create index if not exists ${index("waitlist", "resource_idx")} on ${p.waitlist} (${w("resource")});
${lockTable(p.waitlist, { read: true })}
${renderPolicy(makePolicy({ table: p.waitlist, name: ctx.naming.rename("booking_waitlist_entries_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(w("tenant"), p.read)} or ${w("customerUser")} = (select auth.uid())` }), { target: p.waitlist })}
`;
}

/**
 * Whether a seat is taken over `block`: by a live booking's seat row, or by a
 * live booking's own seat (rows placed before `booking_seats` existed have
 * none).
 */
function seatTaken(
  p: Parts,
  resource: string,
  seat: string,
  block: string,
): string {
  const { b, st } = p;

  return `(exists (
      select 1 from ${p.seats} bs join ${p.bookings} bk on bk.${b("id")} = bs.${st("booking")}
      where bs.${st("resource")} = ${resource} and bs.${st("seat")} = ${seat} and bs.${st("live")}
        and bs.${st("blocked")} && ${block} and ${live(p, "bk")}
    ) or exists (
      select 1 from ${p.bookings} bk
      where bk.${b("resource")} = ${resource} and bk.${b("seat")} = ${seat}
        and ${live(p, "bk")} and bk.${b("blocked")} && ${block}
    ))`;
}

/** Enqueues the job that expires a hold once `expires` passes. */
export function expireJob(p: Parts, id: string, expires: string): string {
  if (!p.ctx.installed("queue")) {
    return "";
  }

  const jobs = p.ctx.of("queue");

  return `perform ${jobs.fn("enqueue_job")}(queue => '${BOOKING_EXPIRE_QUEUE}', payload => jsonb_build_object('bookingId', ${id}), delay => greatest(ceil(extract(epoch from (${expires} - now())))::integer + 1, 1), dedupe_key => 'bookings:expire:' || ${id}::text || ':' || extract(epoch from ${expires})::bigint::text, dedupe_running => false);`;
}

/**
 * Records a charge event for the charge in `v_charge` of the booking in
 * `v_booking`.
 */
function chargeRecord(
  p: Parts,
  type:
    | "booking.charge_added"
    | "booking.charge_paid"
    | "booking.charge_waived",
): string {
  const { b, ch } = p;

  return p.ctx.record({
    type,
    payload: `jsonb_build_object('organizationId', v_booking.${b("tenant")}, 'id', v_booking.${b("id")}, 'resourceId', v_booking.${b("resource")}, 'serviceId', v_booking.${b("service")}, 'chargeId', v_charge.${ch("id")}, 'kind', v_charge.${ch("kind")}, 'amount', v_charge.${ch("amount")}, 'currency', v_charge.${ch("currency")})`,
    subject: `'bookings/' || v_booking.${b("id")}::text`,
    tenant: `v_booking.${b("tenant")}`,
    audit: false,
  });
}

/** Adds a due charge of `kind` and `amount` to the booking in `v_booking`. */
export function addCharge(
  p: Parts,
  kind: string,
  amount: string,
  currency: string,
): string {
  const { b, ch } = p;

  return `insert into ${p.charges} (${ch("tenant")}, ${ch("booking")}, ${ch("kind")}, ${ch("amount")}, ${ch("currency")})
    values (v_booking.${b("tenant")}, v_booking.${b("id")}, '${kind}', ${amount}, ${currency})
    returning * into v_charge;
    ${chargeRecord(p, "booking.charge_added")}`;
}

/** Voids the deposit the booking in `v_booking` still owes. */
export const voidDeposit = (p: Parts): string =>
  `update ${p.charges} x set ${p.ch("status")} = 'void', ${p.ch("settledAt")} = now()
    where x.${p.ch("booking")} = v_booking.${p.b("id")} and x.${p.ch("kind")} = 'deposit' and x.${p.ch("status")} = 'due';`;

function entryRecord(p: Parts, type: CapacityEventType): string {
  const { w } = p;

  return p.ctx.record({
    type,
    payload: `jsonb_build_object('organizationId', v_entry.${w("tenant")}, 'id', v_entry.${w("id")}, 'serviceId', v_entry.${w("service")}, 'startsAt', v_entry.${w("startsAt")}, 'bookingId', v_entry.${w("booking")})`,
    subject: `'booking-waitlist-entries/' || v_entry.${w("id")}::text`,
    tenant: `v_entry.${w("tenant")}`,
    audit: false,
  });
}

/**
 * Ends the waitlist offer the booking in `v_booking` carried, when it was one:
 * an expired hold expires the offer, a cancelled one withdraws it.
 */
export function endOffer(p: Parts, to: "expired" | "withdrawn"): string {
  const { w, b } = p;

  return `for v_entry in
      update ${p.waitlist} x set ${w("status")} = '${to}', ${w("offerHash")} = null, ${w("updatedAt")} = now()
      where x.${w("booking")} = v_booking.${b("id")} and x.${w("status")} = 'offered'
      returning x.*
    loop
      ${entryRecord(p, to === "expired" ? "booking_waitlist_entry.expired" : "booking_waitlist_entry.withdrawn")}
    end loop;`;
}

function entryJson(p: Parts, alias: string): string {
  const { w } = p;

  return `jsonb_build_object('id', ${alias}.${w("id")}, 'serviceId', ${alias}.${w("service")}, 'resourceId', ${alias}.${w("resource")}, 'startsAt', ${alias}.${w("startsAt")}, 'partySize', ${alias}.${w("partySize")}, 'customerName', ${alias}.${w("customerName")}, 'customerEmail', ${alias}.${w("customerEmail")}, 'customerUserId', ${alias}.${w("customerUser")}, 'status', ${alias}.${w("status")}, 'offerExpiresAt', ${alias}.${w("offerExpiresAt")}, 'bookingId', ${alias}.${w("booking")}, 'createdAt', ${alias}.${w("createdAt")})`;
}

function chargeJson(p: Parts, alias: string): string {
  const { ch } = p;

  return `jsonb_build_object('id', ${alias}.${ch("id")}, 'bookingId', ${alias}.${ch("booking")}, 'kind', ${alias}.${ch("kind")}, 'amount', ${alias}.${ch("amount")}, 'currency', ${alias}.${ch("currency")}, 'status', ${alias}.${ch("status")}, 'reference', ${alias}.${ch("reference")}, 'createdAt', ${alias}.${ch("createdAt")}, 'settledAt', ${alias}.${ch("settledAt")})`;
}

function policyJson(p: Parts, alias: string): string {
  const { po } = p;

  return `jsonb_build_object('confirmation', ${alias}.${po("confirmation")}, 'autoConfirmPercent', ${alias}.${po("autoConfirmPercent")}, 'depositAmount', ${alias}.${po("depositAmount")}, 'currency', ${alias}.${po("currency")}, 'unpaidHoldFor', ${alias}.${po("unpaidHoldFor")}::text, 'cancelWindow', ${alias}.${po("cancelWindow")}::text, 'lateCancel', ${alias}.${po("lateCancel")}, 'lateCancelFee', ${alias}.${po("lateCancelFee")}, 'noShowFee', ${alias}.${po("noShowFee")}, 'waitlist', ${alias}.${po("waitlist")}, 'offerFor', ${alias}.${po("offerFor")}::text, 'waitlistLock', ${alias}.${po("waitlistLock")}::text)`;
}

/** The seat helpers `booking_slots` and `place_booking` call. */
export function seatFunctions(p: Parts): string {
  const { ctx, r, av, x } = p;
  const fn = (name: string): string => ctx.fn(name);

  return `
-- The free seats of a resource over block, lowest first.
create or replace function ${fn("booking_free_seats")}(resource uuid, block tstzrange)
returns integer[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(g.seat order by g.seat), '{}'::integer[])
  from ${p.resources} rs, generate_series(1, rs.${r("capacity")}) g(seat)
  where rs.${r("id")} = booking_free_seats.resource
    and not ${seatTaken(p, `rs.${r("id")}`, "g.seat", "booking_free_seats.block")}
$$;
${serviceGrant(`${fn("booking_free_seats")}(uuid, tstzrange)`)}

-- Whether an active resource is open over all of during: its weekly hours in
-- its own time zone plus the exceptions that open it, minus those that close it.
create or replace function ${fn("booking_resource_open")}(resource uuid, during tstzrange)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tz text;
  v_open tstzmultirange;
begin
  select rs.${r("tz")} into v_tz from ${p.resources} rs where rs.${r("id")} = booking_resource_open.resource and rs.${r("active")};
  if not found then
    return false;
  end if;
  select coalesce(range_agg(tstzrange((d.day + a.${av("startsAt")}) at time zone v_tz, (d.day + a.${av("endsAt")}) at time zone v_tz)), '{}'::tstzmultirange)
    into v_open
    from (
      select g::date as day
      from generate_series((lower(booking_resource_open.during) at time zone v_tz)::date - 1, (upper(booking_resource_open.during) at time zone v_tz)::date, interval '1 day') g
    ) d
    join ${p.availability} a on a.${av("resource")} = booking_resource_open.resource and a.${av("weekday")} = extract(isodow from d.day)::integer;
  v_open := v_open + coalesce((select range_agg(e.${x("during")}) from ${p.exceptions} e where e.${x("resource")} = booking_resource_open.resource and e.${x("available")}), '{}'::tstzmultirange);
  v_open := v_open - coalesce((select range_agg(e.${x("during")}) from ${p.exceptions} e where e.${x("resource")} = booking_resource_open.resource and not e.${x("available")}), '{}'::tstzmultirange);
  return v_open @> booking_resource_open.during;
end;
$$;
${serviceGrant(`${fn("booking_resource_open")}(uuid, tstzrange)`)}
`;
}

/** Links, policies, charges, no-shows and the waitlist. */
export function capacityFunctions(p: Parts): string {
  const { ctx, r, s, b, lk, po, ch, w } = p;
  const fn = (name: string): string => ctx.fn(name);

  const manager = (tenant: string): string =>
    allowed(p.scope, tenant, p.manage);

  const forbidden = fail("BOOKING_FORBIDDEN", "not allowed to manage bookings");

  const declareMirror = `v_calendar uuid;
  v_tz text;
  v_title text;
  v_event uuid;`;

  return `
-- Replaces the resources a resource combines with, both ways. A party too big
-- for one resource takes seats on its linked resources too.
create or replace function ${fn("set_booking_resource_links")}(resource uuid, linked uuid[])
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
  select ${r("tenant")} into v_tenant from ${p.resources} where ${r("id")} = set_booking_resource_links.resource;
  if not found or not ${manager("v_tenant")} then
    ${fail("BOOKING_RESOURCE_NOT_FOUND", "resource not found", "P0002")}
  end if;
  if exists (
    select 1 from unnest(coalesce(set_booking_resource_links.linked, '{}'::uuid[])) l
    where not exists (select 1 from ${p.resources} rs where rs.${r("id")} = l and rs.${r("tenant")} = v_tenant)
  ) then
    ${fail("BOOKING_RESOURCE_NOT_FOUND", "a linked resource was not found", "P0002")}
  end if;
  delete from ${p.links} x
  where x.${lk("resource")} = set_booking_resource_links.resource or x.${lk("linked")} = set_booking_resource_links.resource;
  insert into ${p.links} (${lk("tenant")}, ${lk("resource")}, ${lk("linked")})
  select v_tenant, pair.a, pair.b
  from (select distinct l from unnest(coalesce(set_booking_resource_links.linked, '{}'::uuid[])) l where l <> set_booking_resource_links.resource) u,
    lateral (values (set_booking_resource_links.resource, u.l), (u.l, set_booking_resource_links.resource)) pair(a, b);
  get diagnostics v_count = row_count;
  return v_count / 2;
end;
$$;
${userGrant(`${fn("set_booking_resource_links")}(uuid, uuid[])`)}

-- A service's policy, or the defaults when it has none.
create or replace function ${fn("get_booking_policy")}(service uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_policy ${p.policies}%rowtype;
begin
  select ${s("tenant")} into v_tenant from ${p.services} where ${s("id")} = get_booking_policy.service;
  if not found or not (${manager("v_tenant")} or ${p.scope.can("v_tenant", p.read)} or ${p.scope.can("v_tenant", p.create)}) then
    ${fail("BOOKING_SERVICE_NOT_FOUND", "service not found", "P0002")}
  end if;
  select * into v_policy from ${p.policies} x where x.${po("service")} = get_booking_policy.service;
  if not found then
    return ${POLICY_DEFAULTS} || jsonb_build_object('serviceId', get_booking_policy.service);
  end if;
  return ${policyJson(p, "v_policy")} || jsonb_build_object('serviceId', get_booking_policy.service);
end;
$$;
${userGrant(`${fn("get_booking_policy")}(uuid)`)}

-- Sets a service's policy from the keys policy carries; the others keep their
-- value (or default).
create or replace function ${fn("save_booking_policy")}(service uuid, policy jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_item jsonb := coalesce(save_booking_policy.policy, '{}'::jsonb);
  v_old jsonb;
begin
  select ${s("tenant")} into v_tenant from ${p.services} where ${s("id")} = save_booking_policy.service;
  if not found then
    ${fail("BOOKING_SERVICE_NOT_FOUND", "service not found", "P0002")}
  end if;
  if not ${manager("v_tenant")} then
    ${forbidden}
  end if;
  v_old := ${fn("get_booking_policy")}(save_booking_policy.service);
  v_item := v_old || jsonb_strip_nulls(v_item - 'currency') || case when v_item ? 'currency' then jsonb_build_object('currency', v_item -> 'currency') else '{}'::jsonb end;
  insert into ${p.policies} (${po("service")}, ${po("tenant")}, ${po("confirmation")}, ${po("autoConfirmPercent")}, ${po("depositAmount")}, ${po("currency")}, ${po("unpaidHoldFor")}, ${po("cancelWindow")}, ${po("lateCancel")}, ${po("lateCancelFee")}, ${po("noShowFee")}, ${po("waitlist")}, ${po("offerFor")}, ${po("waitlistLock")}, ${po("updatedAt")})
  values (save_booking_policy.service, v_tenant, v_item ->> 'confirmation', (v_item ->> 'autoConfirmPercent')::integer, (v_item ->> 'depositAmount')::bigint, upper(v_item ->> 'currency'),
    (v_item ->> 'unpaidHoldFor')::interval, (v_item ->> 'cancelWindow')::interval, v_item ->> 'lateCancel', (v_item ->> 'lateCancelFee')::bigint, (v_item ->> 'noShowFee')::bigint,
    (v_item ->> 'waitlist')::boolean, (v_item ->> 'offerFor')::interval, (v_item ->> 'waitlistLock')::interval, now())
  on conflict (${po("service")}) do update set
    ${po("confirmation")} = excluded.${po("confirmation")}, ${po("autoConfirmPercent")} = excluded.${po("autoConfirmPercent")},
    ${po("depositAmount")} = excluded.${po("depositAmount")}, ${po("currency")} = excluded.${po("currency")},
    ${po("unpaidHoldFor")} = excluded.${po("unpaidHoldFor")}, ${po("cancelWindow")} = excluded.${po("cancelWindow")},
    ${po("lateCancel")} = excluded.${po("lateCancel")}, ${po("lateCancelFee")} = excluded.${po("lateCancelFee")},
    ${po("noShowFee")} = excluded.${po("noShowFee")}, ${po("waitlist")} = excluded.${po("waitlist")},
    ${po("offerFor")} = excluded.${po("offerFor")}, ${po("waitlistLock")} = excluded.${po("waitlistLock")},
    ${po("updatedAt")} = now();
  return ${fn("get_booking_policy")}(save_booking_policy.service);
end;
$$;
${userGrant(`${fn("save_booking_policy")}(uuid, jsonb)`)}

-- Marks a confirmed booking that has started as a no-show, and adds the
-- policy's no-show fee as a due charge.
create or replace function ${fn("mark_booking_no_show")}(booking uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${p.bookings}%rowtype;
  v_charge ${p.charges}%rowtype;
  v_policy ${p.policies}%rowtype;
begin
  select * into v_booking from ${p.bookings} bk where bk.${b("id")} = mark_booking_no_show.booking for update;
  if not found then
    ${fail("BOOKING_NOT_FOUND", "booking not found", "P0002")}
  end if;
  if not ${manager(`v_booking.${b("tenant")}`)} then
    ${forbidden}
  end if;
  if v_booking.${b("noShowAt")} is not null then
    return ${bookingJson(p, "v_booking")};
  end if;
  if v_booking.${b("status")} <> 'confirmed' or lower(v_booking.${b("during")}) > now() then
    ${conflict("BOOKING_NOT_STARTED", "only a confirmed booking that has started can be a no-show")}
  end if;
  update ${p.bookings} bk set ${b("noShowAt")} = now(), ${b("updatedAt")} = now()
  where bk.${b("id")} = v_booking.${b("id")} returning * into v_booking;
  select * into v_policy from ${p.policies} x where x.${po("service")} = v_booking.${b("service")};
  if found and v_policy.${po("noShowFee")} > 0 then
    ${addCharge(p, "no_show", `v_policy.${po("noShowFee")}`, `v_policy.${po("currency")}`)}
  end if;
  ${ctx.record({
    type: "booking.no_show_recorded",
    payload: `jsonb_build_object('organizationId', v_booking.${b("tenant")}, 'id', v_booking.${b("id")}, 'resourceId', v_booking.${b("resource")}, 'serviceId', v_booking.${b("service")})`,
    subject: `'bookings/' || v_booking.${b("id")}::text`,
    tenant: `v_booking.${b("tenant")}`,
    audit: false,
  })}
  return ${bookingJson(p, "v_booking")};
end;
$$;
${userGrant(`${fn("mark_booking_no_show")}(uuid)`)}

-- A booking's charges, as the caller: a reader of the tenant, or its customer.
create or replace function ${fn("list_booking_charges")}(booking uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${chargeJson(p, "x")} order by x.${ch("createdAt")}, x.${ch("id")}), '[]'::jsonb)
  from ${p.charges} x
  where x.${ch("booking")} = list_booking_charges.booking
$$;
${userGrant(`${fn("list_booking_charges")}(uuid)`)}

-- Settles a due charge as paid (the app took the money; reference is its
-- payment id) or waived. A paid deposit moves its hold on: to approval when
-- the policy is manual, else to confirmed.
create or replace function ${fn("settle_booking_charge")}(charge uuid, to_status text, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_charge ${p.charges}%rowtype;
  v_booking ${p.bookings}%rowtype;
  v_policy ${p.policies}%rowtype;
begin
  select * into v_charge from ${p.charges} x where x.${ch("id")} = settle_booking_charge.charge for update;
  if not found then
    ${fail("BOOKING_CHARGE_NOT_FOUND", "charge not found", "P0002")}
  end if;
  if not ${manager(`v_charge.${ch("tenant")}`)} then
    ${forbidden}
  end if;
  if settle_booking_charge.to_status is null or settle_booking_charge.to_status not in ('paid', 'waived') then
    ${fail("BOOKING_STATUS_INVALID", "settle a charge as paid or waived", "22023")}
  end if;
  if v_charge.${ch("status")} = settle_booking_charge.to_status then
    return ${chargeJson(p, "v_charge")};
  end if;
  if v_charge.${ch("status")} <> 'due' then
    ${conflict("BOOKING_CHARGE_SETTLED", "the charge is already settled")}
  end if;
  update ${p.charges} x set ${ch("status")} = settle_booking_charge.to_status, ${ch("reference")} = coalesce(settle_booking_charge.reference, x.${ch("reference")}), ${ch("settledAt")} = now()
  where x.${ch("id")} = v_charge.${ch("id")} returning * into v_charge;
  select * into v_booking from ${p.bookings} bk where bk.${b("id")} = v_charge.${ch("booking")} for update;
  if settle_booking_charge.to_status = 'paid' then
    ${chargeRecord(p, "booking.charge_paid")}
  else
    ${chargeRecord(p, "booking.charge_waived")}
  end if;
  if v_charge.${ch("kind")} = 'deposit' and v_booking.${b("status")} = 'hold' and v_booking.${b("awaiting")} = 'deposit' and v_booking.${b("holdExpiresAt")} > now() then
    select * into v_policy from ${p.policies} x where x.${po("service")} = v_booking.${b("service")};
    if found and v_policy.${po("confirmation")} = 'manual' then
      update ${p.bookings} bk set ${b("awaiting")} = 'approval', ${b("holdExpiresAt")} = lower(bk.${b("during")}), ${b("updatedAt")} = now()
      where bk.${b("id")} = v_booking.${b("id")} returning * into v_booking;
      ${expireJob(p, `v_booking.${b("id")}`, `v_booking.${b("holdExpiresAt")}`)}
    else
      update ${p.bookings} bk set ${b("awaiting")} = null where bk.${b("id")} = v_booking.${b("id")};
      perform ${fn("change_booking")}(v_booking.${b("id")}, 'confirmed', null, null);
    end if;
  end if;
  return ${chargeJson(p, "v_charge")};
end;
$$;
${userGrant(`${fn("settle_booking_charge")}(uuid, text, text)`)}

-- Adds a customer to the waitlist of a slot that is full for their party.
create or replace function ${fn("add_booking_waitlist_entry")}(service uuid, starts_at timestamptz, customer jsonb, party integer, resource uuid, customer_user uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_service ${p.services}%rowtype;
  v_policy ${p.policies}%rowtype;
  v_entry ${p.waitlist}%rowtype;
  v_party integer := coalesce(add_booking_waitlist_entry.party, 1);
begin
  select * into v_service from ${p.services} sv where sv.${s("id")} = add_booking_waitlist_entry.service and sv.${s("active")};
  if not found then
    ${fail("BOOKING_SERVICE_NOT_FOUND", "service not found", "P0002")}
  end if;
  select * into v_policy from ${p.policies} x where x.${po("service")} = add_booking_waitlist_entry.service;
  if not found or not v_policy.${po("waitlist")} or add_booking_waitlist_entry.starts_at is null
    or add_booking_waitlist_entry.starts_at - v_policy.${po("waitlistLock")} <= now() then
    ${conflict("BOOKING_WAITLIST_CLOSED", "the waitlist is closed for that slot")}
  end if;
  if v_party < 1 or v_party > v_service.${s("maxParty")} then
    ${fail("BOOKING_PARTY_INVALID", "the party is larger than the service allows", "22023")}
  end if;
  if add_booking_waitlist_entry.resource is not null and not exists (
    select 1 from ${p.resources} rs where rs.${r("id")} = add_booking_waitlist_entry.resource and rs.${r("tenant")} = v_service.${s("tenant")}
  ) then
    ${fail("BOOKING_RESOURCE_NOT_FOUND", "resource not found", "P0002")}
  end if;
  if exists (
    select 1 from ${fn("booking_slots")}(add_booking_waitlist_entry.service, add_booking_waitlist_entry.starts_at, add_booking_waitlist_entry.starts_at + v_service.${s("duration")}, null, add_booking_waitlist_entry.resource, v_party) t
    where t.starts_at = add_booking_waitlist_entry.starts_at
  ) then
    ${conflict("BOOKING_SLOT_OPEN", "the slot is open: book it instead")}
  end if;
  insert into ${p.waitlist} (${w("tenant")}, ${w("service")}, ${w("resource")}, ${w("startsAt")}, ${w("partySize")}, ${w("customerName")}, ${w("customerEmail")}, ${w("customerUser")})
  values (v_service.${s("tenant")}, add_booking_waitlist_entry.service, add_booking_waitlist_entry.resource, add_booking_waitlist_entry.starts_at, v_party,
    add_booking_waitlist_entry.customer ->> 'name', lower(add_booking_waitlist_entry.customer ->> 'email'), add_booking_waitlist_entry.customer_user)
  returning * into v_entry;
  ${entryRecord(p, "booking_waitlist_entry.created")}
  return ${entryJson(p, "v_entry")};
end;
$$;
${serviceGrant(`${fn("add_booking_waitlist_entry")}(uuid, timestamptz, jsonb, integer, uuid, uuid)`)}

-- A member joins the waitlist for themself, or a manager for anyone.
create or replace function ${fn("join_booking_waitlist")}(service uuid, starts_at timestamptz, customer jsonb, party integer default 1, resource uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_customer jsonb := coalesce(join_booking_waitlist.customer, '{}'::jsonb);
  v_user uuid := auth.uid();
begin
  select ${s("tenant")} into v_tenant from ${p.services} where ${s("id")} = join_booking_waitlist.service;
  if not found then
    ${fail("BOOKING_SERVICE_NOT_FOUND", "service not found", "P0002")}
  end if;
  if ${manager("v_tenant")} then
    v_user := coalesce(nullif(v_customer ->> 'userId', '')::uuid, v_user);
  elsif not ${p.scope.can("v_tenant", p.create)} then
    ${fail("BOOKING_FORBIDDEN", "not allowed to book")}
  else
    v_customer := v_customer || jsonb_build_object('email', coalesce(v_customer ->> 'email', auth.email()));
  end if;
  return ${fn("add_booking_waitlist_entry")}(join_booking_waitlist.service, join_booking_waitlist.starts_at, v_customer, join_booking_waitlist.party, join_booking_waitlist.resource, v_user);
end;
$$;
${userGrant(`${fn("join_booking_waitlist")}(uuid, timestamptz, jsonb, integer, uuid)`)}

-- Leaves the waitlist: the customer, or a manager. An open offer's hold is
-- cancelled, which offers the seat to the next entry.
create or replace function ${fn("leave_booking_waitlist")}(entry uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entry ${p.waitlist}%rowtype;
begin
  select * into v_entry from ${p.waitlist} x where x.${w("id")} = leave_booking_waitlist.entry for update;
  if not found or not (${manager(`v_entry.${w("tenant")}`)} or coalesce(v_entry.${w("customerUser")} = auth.uid(), false)) then
    ${fail("BOOKING_WAITLIST_ENTRY_NOT_FOUND", "waitlist entry not found", "P0002")}
  end if;
  if v_entry.${w("status")} not in ('waiting', 'offered') then
    return ${entryJson(p, "v_entry")};
  end if;
  update ${p.waitlist} x set ${w("status")} = 'withdrawn', ${w("offerHash")} = null, ${w("updatedAt")} = now()
  where x.${w("id")} = v_entry.${w("id")} returning * into v_entry;
  ${entryRecord(p, "booking_waitlist_entry.withdrawn")}
  if v_entry.${w("booking")} is not null and exists (
    select 1 from ${p.bookings} bk where bk.${b("id")} = v_entry.${w("booking")} and bk.${b("status")} = 'hold' and bk.${b("awaiting")} = 'offer'
  ) then
    perform ${fn("release_booking_offer")}(v_entry.${w("booking")});
  end if;
  return ${entryJson(p, "v_entry")};
end;
$$;
${userGrant(`${fn("leave_booking_waitlist")}(uuid)`)}

-- Cancels an offer's hold without the customer's access token, and offers
-- the seat on.
create or replace function ${fn("release_booking_offer")}(booking uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_booking ${p.bookings}%rowtype;
begin
  update ${p.bookings} bk set ${b("status")} = 'cancelled', ${b("holdExpiresAt")} = null, ${b("awaiting")} = null, ${b("cancelledAt")} = now(), ${b("cancelReason")} = 'waitlist', ${b("updatedAt")} = now()
  where bk.${b("id")} = release_booking_offer.booking and bk.${b("status")} = 'hold' and bk.${b("awaiting")} = 'offer'
  returning * into v_booking;
  if found then
    ${p.ctx.record({
      type: "booking.cancelled",
      payload: `jsonb_build_object('organizationId', v_booking.${b("tenant")}, 'id', v_booking.${b("id")}, 'resourceId', v_booking.${b("resource")}, 'serviceId', v_booking.${b("service")})`,
      subject: `'bookings/' || v_booking.${b("id")}::text`,
      tenant: `v_booking.${b("tenant")}`,
      audit: false,
    })}
    perform ${fn("offer_booking_slot")}(v_booking.${b("service")}, v_booking.${b("resource")}, lower(v_booking.${b("during")}));
  end if;
end;
$$;
${serviceGrant(`${fn("release_booking_offer")}(uuid)`)}

-- The waitlist of a service as the caller sees it (readers, or a customer
-- their own entries), by slot and then by who came first.
create or replace function ${fn("list_booking_waitlist")}(service uuid, starts_at timestamptz default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${entryJson(p, "x")} order by x.${w("startsAt")}, x.${w("createdAt")}, x.${w("id")}), '[]'::jsonb)
  from ${p.waitlist} x
  where x.${w("service")} = list_booking_waitlist.service
    and (list_booking_waitlist.starts_at is null or x.${w("startsAt")} = list_booking_waitlist.starts_at)
$$;
${userGrant(`${fn("list_booking_waitlist")}(uuid, timestamptz)`)}

-- Offers a freed slot to the waitlist: each waiting entry, first come first,
-- whose party now fits gets a hold (awaiting 'offer') that lasts offer_for,
-- and never past the lock window before the start. Within the lock window
-- nothing is offered.
create or replace function ${fn("offer_booking_slot")}(service uuid, resource uuid, starts_at timestamptz)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_service ${p.services}%rowtype;
  v_policy ${p.policies}%rowtype;
  v_entry ${p.waitlist}%rowtype;
  v_until timestamptz;
  v_resource uuid;
  v_placed jsonb;
  v_count integer := 0;
begin
  select * into v_policy from ${p.policies} x where x.${po("service")} = offer_booking_slot.service;
  if not found or not v_policy.${po("waitlist")} or offer_booking_slot.starts_at - v_policy.${po("waitlistLock")} <= now() then
    return 0;
  end if;
  select * into v_service from ${p.services} sv where sv.${s("id")} = offer_booking_slot.service and sv.${s("active")};
  if not found then
    return 0;
  end if;
  v_until := least(now() + v_policy.${po("offerFor")}, offer_booking_slot.starts_at - v_policy.${po("waitlistLock")});
  for v_entry in
    select * from ${p.waitlist} x
    where x.${w("service")} = offer_booking_slot.service and x.${w("startsAt")} = offer_booking_slot.starts_at and x.${w("status")} = 'waiting'
    order by x.${w("createdAt")}, x.${w("id")}
    for update skip locked
  loop
    select t.resource_id into v_resource
    from ${fn("booking_slots")}(offer_booking_slot.service, offer_booking_slot.starts_at, offer_booking_slot.starts_at + v_service.${s("duration")}, null, v_entry.${w("resource")}, v_entry.${w("partySize")}) t
    where t.starts_at = offer_booking_slot.starts_at
    order by (t.resource_id = offer_booking_slot.resource) desc, t.resource_id
    limit 1;
    continue when v_resource is null;
    begin
      v_placed := ${fn("place_booking")}(offer_booking_slot.service, v_resource, offer_booking_slot.starts_at,
        jsonb_build_object('name', v_entry.${w("customerName")}, 'email', v_entry.${w("customerEmail")}), false, v_entry.${w("customerUser")}, v_entry.${w("partySize")}, v_until);
    exception when exclusion_violation then
      continue;
    end;
    update ${p.waitlist} x set ${w("status")} = 'offered', ${w("booking")} = (v_placed ->> 'id')::uuid, ${w("offerExpiresAt")} = v_until, ${w("updatedAt")} = now()
    where x.${w("id")} = v_entry.${w("id")} returning * into v_entry;
    ${entryRecord(p, "booking_waitlist_entry.offered")}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("offer_booking_slot")}(uuid, uuid, timestamptz)`)}

-- A single-use token that claims an open offer, for the app to send the
-- customer. A new token replaces the one before it.
create or replace function ${fn("issue_booking_waitlist_token")}(entry uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entry ${p.waitlist}%rowtype;
  v_token text := encode(extensions.gen_random_bytes(24), 'hex');
begin
  select * into v_entry from ${p.waitlist} x where x.${w("id")} = issue_booking_waitlist_token.entry for update;
  if not found or not ${manager(`v_entry.${w("tenant")}`)} then
    ${fail("BOOKING_WAITLIST_ENTRY_NOT_FOUND", "waitlist entry not found", "P0002")}
  end if;
  if v_entry.${w("status")} <> 'offered' or v_entry.${w("offerExpiresAt")} <= now() then
    ${conflict("BOOKING_OFFER_EXPIRED", "the entry has no open offer")}
  end if;
  update ${p.waitlist} x set ${w("offerHash")} = ${sha256HexSql("convert_to(v_token, 'utf8')")}, ${w("updatedAt")} = now()
  where x.${w("id")} = v_entry.${w("id")};
  return v_token;
end;
$$;
${userGrant(`${fn("issue_booking_waitlist_token")}(uuid)`)}

-- Claims an offer with its token, once. The hold then follows the service's
-- policy: it waits for the deposit, for approval, or is confirmed. Returns the
-- booking with a new access token.
create or replace function ${fn("claim_booking_waitlist_offer")}(token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entry ${p.waitlist}%rowtype;
  v_booking ${p.bookings}%rowtype;
  v_policy ${p.policies}%rowtype;
  v_charge ${p.charges}%rowtype;
  v_access text := encode(extensions.gen_random_bytes(24), 'hex');
  v_result jsonb;
  ${declareMirror}
begin
  if claim_booking_waitlist_offer.token is null or claim_booking_waitlist_offer.token !~ '^[0-9a-f]{48}$' then
    ${fail("BOOKING_OFFER_INVALID", "unknown or used offer", "P0002")}
  end if;
  select * into v_entry from ${p.waitlist} x
  where x.${w("offerHash")} = ${sha256HexSql("convert_to(claim_booking_waitlist_offer.token, 'utf8')")} for update;
  if not found or v_entry.${w("status")} <> 'offered' then
    ${fail("BOOKING_OFFER_INVALID", "unknown or used offer", "P0002")}
  end if;
  select * into v_booking from ${p.bookings} bk where bk.${b("id")} = v_entry.${w("booking")} for update;
  if not found or v_booking.${b("status")} <> 'hold' or v_booking.${b("awaiting")} is distinct from 'offer' or v_booking.${b("holdExpiresAt")} <= now() then
    ${conflict("BOOKING_OFFER_EXPIRED", "the offer has expired")}
  end if;
  update ${p.waitlist} x set ${w("status")} = 'claimed', ${w("offerHash")} = null, ${w("updatedAt")} = now()
  where x.${w("id")} = v_entry.${w("id")} returning * into v_entry;
  ${entryRecord(p, "booking_waitlist_entry.claimed")}
  select * into v_policy from ${p.policies} x where x.${po("service")} = v_booking.${b("service")};
  if found and v_policy.${po("depositAmount")} > 0 then
    update ${p.bookings} bk set ${b("awaiting")} = 'deposit', ${b("holdExpiresAt")} = least(now() + v_policy.${po("unpaidHoldFor")}, lower(bk.${b("during")})),
      ${b("accessHash")} = ${sha256HexSql("convert_to(v_access, 'utf8')")}, ${b("updatedAt")} = now()
    where bk.${b("id")} = v_booking.${b("id")} returning * into v_booking;
    ${addCharge(p, "deposit", `v_policy.${po("depositAmount")}`, `v_policy.${po("currency")}`)}
    ${expireJob(p, `v_booking.${b("id")}`, `v_booking.${b("holdExpiresAt")}`)}
    v_result := ${bookingJson(p, "v_booking")};
  elsif found and v_policy.${po("confirmation")} = 'manual' then
    update ${p.bookings} bk set ${b("awaiting")} = 'approval', ${b("holdExpiresAt")} = lower(bk.${b("during")}),
      ${b("accessHash")} = ${sha256HexSql("convert_to(v_access, 'utf8')")}, ${b("updatedAt")} = now()
    where bk.${b("id")} = v_booking.${b("id")} returning * into v_booking;
    ${expireJob(p, `v_booking.${b("id")}`, `v_booking.${b("holdExpiresAt")}`)}
    v_result := ${bookingJson(p, "v_booking")};
  else
    update ${p.bookings} bk set ${b("awaiting")} = null, ${b("accessHash")} = ${sha256HexSql("convert_to(v_access, 'utf8')")}
    where bk.${b("id")} = v_booking.${b("id")};
    v_result := ${fn("change_booking")}(v_booking.${b("id")}, 'confirmed', null, v_access);
  end if;
  return v_result || jsonb_build_object('accessToken', v_access);
end;
$$;
revoke all on function ${fn("claim_booking_waitlist_offer")}(text) from public;
grant execute on function ${fn("claim_booking_waitlist_offer")}(text) to anon, authenticated, service_role;
`;
}

/** The capacity, policy and waitlist functions the client calls. */
export function capacityContract(ctx: {
  readonly installed: (name: string) => boolean;
}): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "set_booking_resource_links",
      args: ["uuid", "uuid[]"],
      returns: "integer",
    },
    { name: "get_booking_policy", args: ["uuid"], returns: "jsonb" },
    { name: "save_booking_policy", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "mark_booking_no_show", args: ["uuid"], returns: "jsonb" },
    { name: "list_booking_charges", args: ["uuid"], returns: "jsonb" },
    {
      name: "settle_booking_charge",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "join_booking_waitlist",
      args: ["uuid", "timestamptz", "jsonb", "integer", "uuid"],
      returns: "jsonb",
    },
    { name: "leave_booking_waitlist", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_booking_waitlist",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "issue_booking_waitlist_token", args: ["uuid"], returns: "text" },
    { name: "claim_booking_waitlist_offer", args: ["text"], returns: "jsonb" },
    ...(ctx.installed("share-links")
      ? [
          {
            name: "public_join_booking_waitlist",
            args: ["text", "timestamptz", "jsonb", "integer", "uuid"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}
