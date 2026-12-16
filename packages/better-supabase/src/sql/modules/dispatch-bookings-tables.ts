import type { BlockSqlContext } from "../context.ts";

import { JOURNAL_KINDS } from "../../blocks/dispatch/booking-statuses.ts";
import { sqlIdent } from "../../core/template.ts";
import { statesCheck } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { DISPATCH_MACHINES } from "./dispatch-machines.ts";
import { list } from "./dispatch-tables.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/**
 * The booking tables of `dispatch`: a booking is one technician's visit to a
 * work order, a journal entry is time spent on it, and a posting is the
 * back-office step that closes a done work order into billable lines.
 */
export function bookingTables(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const orders = ctx.table("workOrders");
  const bookings = ctx.table("workOrderBookings");
  const journals = ctx.table("bookingJournals");
  const postings = ctx.table("postings");
  const w = (column: string): string => ctx.col("workOrders", column);
  const b = (column: string): string => ctx.col("workOrderBookings", column);
  const j = (column: string): string => ctx.col("bookingJournals", column);
  const p = (column: string): string => ctx.col("postings", column);
  const read = ctx.permission("read", moduleOperations("dispatch").read);
  const readable = (tenant: string): string => ctx.scope.check(tenant, read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, using: string): string => {
    const table = ctx.table(logical);

    return `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using }), { target: table })}`;
  };

  // post_work_order inserts on conflict on the work order; the app's table
  // needs an index for it.
  const postingKeyIndex = ctx.owns("postings")
    ? ""
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("postings").name}_${ctx.colName("postings", "workOrder")}_key`)} on ${postings} (${p("workOrder")});\n`;

  return `
-- Bookings: one technician's visit to a work order. A work order can have
-- several, one after another or side by side, and its status follows from
-- them. A booking carries its own lifecycle; completes_work_order says that
-- the visit finished the whole job.
create table if not exists ${bookings} (
  ${b("id")} uuid primary key default gen_random_uuid(),
  ${b("tenant")} ${ctx.idType} not null,
  ${b("workOrder")} uuid not null references ${orders} (${w("id")}) on delete cascade,
  ${b("technician")} uuid references auth.users (id) on delete set null,
  ${b("startsAt")} timestamptz not null,
  ${b("endsAt")} timestamptz not null,
  ${b("status")} text not null default 'scheduled' check (${statesCheck(ctx, DISPATCH_MACHINES, "workOrderBookings")}),
  ${b("substatus")} text check (${b("substatus")} is null or length(${b("substatus")}) between 1 and 60),
  ${b("completesWorkOrder")} boolean not null default false,
  ${b("enRouteAt")} timestamptz,
  ${b("arrivedAt")} timestamptz,
  ${b("completedAt")} timestamptz,
  ${b("cancelledAt")} timestamptz,
  ${b("note")} text check (${b("note")} is null or length(${b("note")}) <= 10000),
  ${b("createdBy")} uuid,
  ${b("createdAt")} timestamptz not null default now(),
  ${b("updatedAt")} timestamptz not null default now(),
  check (${b("endsAt")} > ${b("startsAt")}),
  check (not ${b("completesWorkOrder")} or ${b("status")} = 'completed')
);
create index if not exists ${index("workOrderBookings", "order_idx")} on ${bookings} (${b("workOrder")}, ${b("startsAt")});
create index if not exists ${index("workOrderBookings", "slot_idx")} on ${bookings} (${b("technician")}, ${b("startsAt")}) where ${b("status")} in ('scheduled', 'en_route', 'on_site');
create index if not exists ${index("workOrderBookings", "technician_idx")} on ${bookings} (${b("technician")}) where ${b("technician")} is not null;
create index if not exists ${index("workOrderBookings", "tenant_idx")} on ${bookings} (${b("tenant")}, ${b("startsAt")});
${lockModuleTable(ctx, "workOrderBookings", { read: true })}
${readPolicy("workOrderBookings", `${b("technician")} = (select auth.uid()) or ${readable(b("tenant"))}`)}
-- A booking's journal: working, travel and break time, each billable or not.
create table if not exists ${journals} (
  ${j("id")} uuid primary key default gen_random_uuid(),
  ${j("tenant")} ${ctx.idType} not null,
  ${j("booking")} uuid not null references ${bookings} (${b("id")}) on delete cascade,
  ${j("kind")} text not null check (${j("kind")} in (${list(JOURNAL_KINDS)})),
  ${j("startedAt")} timestamptz not null,
  ${j("endedAt")} timestamptz not null,
  ${j("billable")} boolean not null,
  ${j("recordedBy")} uuid,
  ${j("createdAt")} timestamptz not null default now(),
  check (${j("endedAt")} > ${j("startedAt")})
);
create index if not exists ${index("bookingJournals", "booking_idx")} on ${journals} (${j("booking")}, ${j("startedAt")});
create index if not exists ${index("bookingJournals", "tenant_idx")} on ${journals} (${j("tenant")});
${lockModuleTable(ctx, "bookingJournals", { read: true })}
${readPolicy("bookingJournals", readable(j("tenant")))}
-- A posting closes a done work order once: the billable time and the parts as
-- lines for invoicing. A work order has at most one.
create table if not exists ${postings} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("workOrder")} uuid not null unique references ${orders} (${w("id")}) on delete cascade,
  ${p("lines")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${p("lines")}) = 'array'),
  ${p("billableSeconds")} integer not null default 0 check (${p("billableSeconds")} >= 0),
  ${p("postedBy")} uuid,
  ${p("postedAt")} timestamptz not null default now()
);
${postingKeyIndex}create index if not exists ${index("postings", "tenant_idx")} on ${postings} (${p("tenant")}, ${p("postedAt")} desc);
${lockModuleTable(ctx, "postings", { read: true })}
${readPolicy("postings", readable(p("tenant")))}
`;
}
