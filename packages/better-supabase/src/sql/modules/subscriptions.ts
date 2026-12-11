import type { SubscriptionsEvents } from "../../blocks/subscriptions/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";
import { transitionTrigger } from "./state-machine.ts";
import { subscriptionsBilling } from "./subscriptions-billing.ts";
import {
  SUBSCRIPTION_RESERVED,
  subscriptionsFunctions,
} from "./subscriptions-functions.ts";

const SUBSCRIPTION = [
  "organizationId",
  "id",
  "planId",
  "partyType",
  "partyId",
  "status",
  "currency",
  "inException",
] as const;

const CHANGE = [
  "organizationId",
  "id",
  "changeId",
  "kind",
  "effectiveOn",
  "amount",
  "currency",
] as const;

const CHARGE = [
  "organizationId",
  "id",
  "periodId",
  "invoiceId",
  "amount",
  "currency",
  "attempt",
  "reason",
  "nextAttemptAt",
] as const;

const PLAN = [
  "organizationId",
  "id",
  "code",
  "intervalUnit",
  "intervalCount",
  "billingMode",
  "currency",
  "price",
  "active",
] as const;

const EVENTS: BlockSqlEvents<SubscriptionsEvents> = {
  "subscription.created": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.activated": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.paused": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.resumed": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.renewed": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.closed": { subject: "subscriptions", payload: SUBSCRIPTION },
  "subscription.exception_cleared": {
    subject: "subscriptions",
    payload: SUBSCRIPTION,
  },
  "subscription.invoiced": {
    subject: "subscriptions",
    payload: [
      "organizationId",
      "id",
      "periodId",
      "periodStart",
      "periodEnd",
      "invoiceId",
      "amount",
      "currency",
    ],
  },
  "subscription.charged": { subject: "subscriptions", payload: CHARGE },
  "subscription.charge_failed": { subject: "subscriptions", payload: CHARGE },
  "subscription.changed": { subject: "subscriptions", payload: CHANGE },
  "subscription.expanded": { subject: "subscriptions", payload: CHANGE },
  "subscription.end_scheduled": { subject: "subscriptions", payload: CHANGE },
  "subscription_plan.created": { subject: "subscription-plans", payload: PLAN },
  "subscription_plan.updated": { subject: "subscription-plans", payload: PLAN },
};

/** The statuses of a subscription. */
export const SUBSCRIPTION_STATUSES = [
  "draft",
  "active",
  "paused",
  "closed",
] as const;

const NAMES: BlockSqlNames = {
  entities: {
    subscription: {
      table: "subscriptions",
      singular: "subscription",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "manage" },
        search: { title: "title", body: [] },
      },
    },
    subscription_plan: { table: "plans", singular: "subscription_plan" },
  },
  events: EVENTS,
  hooks: [
    "before_subscription_create",
    "after_subscription_create",
    "before_subscription_close",
    "after_subscription_close",
    "before_subscription_bill",
    "after_subscription_bill",
    "before_subscription_charge",
    "after_subscription_charge",
    "after_subscription_charge_failed",
  ],
  options: ["maxCatchUp", "issue"],
  tables: {
    plans: {
      name: "subscription_plans",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        code: "code",
        name: "name",
        description: "description",
        currency: "currency",
        price: "price",
        intervalUnit: "interval_unit",
        intervalCount: "interval_count",
        billingMode: "billing_mode",
        alignToPeriodStart: "align_to_period_start",
        graceDays: "grace_days",
        closeAfterDays: "close_after_days",
        termsDays: "terms_days",
        active: "active",
        metadata: "metadata",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    planPrices: {
      name: "subscription_plan_prices",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        tenant: "tenant_id",
        plan: "plan_id",
        pricelist: "pricelist",
        currency: "currency",
        price: "price",
        updatedAt: "updated_at",
      },
    },
    subscriptions: {
      name: "subscriptions",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        plan: "plan_id",
        partyType: "party_type",
        partyId: "party_id",
        partyRole: "party_role",
        title: "title",
        status: "status",
        currency: "currency",
        pricelist: "pricelist",
        billingMode: "billing_mode",
        intervalUnit: "interval_unit",
        intervalCount: "interval_count",
        alignToPeriodStart: "align_to_period_start",
        startDate: "start_date",
        anchorDate: "anchor_date",
        periodNo: "period_no",
        resumeFrom: "resume_from",
        nextInvoiceDate: "next_invoice_date",
        endDate: "end_date",
        pausedAt: "paused_at",
        resumesOn: "resumes_on",
        closedAt: "closed_at",
        closeReason: "close_reason",
        inException: "in_exception",
        exceptionReason: "exception_reason",
        exceptionSince: "exception_at",
        autopay: "autopay",
        customerRef: "customer_ref",
        paymentMethodRef: "payment_method_ref",
        mandateRef: "mandate_ref",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    lines: {
      name: "subscription_lines",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subscription: "subscription_id",
        kind: "kind",
        description: "description",
        quantity: "quantity",
        unitPrice: "unit_price",
        startsOn: "starts_on",
        endsOn: "ends_on",
        createdAt: "created_at",
      },
    },
    periods: {
      name: "subscription_periods",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subscription: "subscription_id",
        periodNo: "period_no",
        periodStart: "period_start",
        periodEnd: "period_end",
        nominalDays: "nominal_days",
        invoice: "invoice_id",
        recurringAmount: "recurring_amount",
        amount: "amount",
        currency: "currency",
        invoicedOn: "invoiced_on",
        chargeStatus: "charge_status",
        attempts: "attempts",
        nextAttemptAt: "next_attempt_at",
        paymentRef: "payment_ref",
        failureReason: "failure_reason",
        paidAt: "paid_at",
        createdAt: "created_at",
      },
    },
    events: {
      name: "subscription_events",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subscription: "subscription_id",
        type: "type",
        data: "data",
        actor: "actor_id",
        occurredAt: "occurred_at",
      },
    },
    changes: {
      name: "subscription_changes",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subscription: "subscription_id",
        kind: "kind",
        effectiveOn: "effective_on",
        status: "status",
        payload: "payload",
        amount: "amount",
        invoice: "invoice_id",
        billedPeriod: "billed_period_id",
        createdBy: "created_by",
        createdAt: "created_at",
        appliedAt: "applied_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const plans = ctx.table("plans");
  const prices = ctx.table("planPrices");
  const subs = ctx.table("subscriptions");
  const lines = ctx.table("lines");
  const periods = ctx.table("periods");
  const events = ctx.table("events");
  const changes = ctx.table("changes");
  const p = (column: string): string => ctx.col("plans", column);
  const z = (column: string): string => ctx.col("planPrices", column);
  const s = (column: string): string => ctx.col("subscriptions", column);
  const l = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("periods", column);
  const e = (column: string): string => ctx.col("events", column);
  const c = (column: string): string => ctx.col("changes", column);
  const read = ctx.permission("read", moduleOperations("subscriptions").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  const money = (column: string): string =>
    `${column} bigint not null default 0 check (${column} >= 0)`;

  return `
-- What a customer subscribes to: a recurring price per period of N weeks,
-- months or years, billed in advance (prepaid) or in arrears (postpaid). With
-- align_to_period_start the first period is a prorated stub up to the next
-- calendar boundary. grace_days and close_after_days drive the dunning clock.
create table if not exists ${plans} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("code")} text not null check (${p("code")} ~ '^[a-z0-9][a-z0-9_.-]{0,60}$'),
  ${p("name")} text not null check (length(${p("name")}) between 1 and 200),
  ${p("description")} text check (${p("description")} is null or length(${p("description")}) <= 2000),
  ${p("currency")} char(3) not null check (${p("currency")} ~ '^[A-Z]{3}$'),
  -- Minor units per period (ADR 0037). A pricelist can override it per currency.
  ${money(p("price"))},
  ${p("intervalUnit")} text not null default 'month' check (${p("intervalUnit")} in ('week', 'month', 'year')),
  ${p("intervalCount")} integer not null default 1 check (${p("intervalCount")} between 1 and 120),
  ${p("billingMode")} text not null default 'prepaid' check (${p("billingMode")} in ('prepaid', 'postpaid')),
  ${p("alignToPeriodStart")} boolean not null default false,
  -- Days past the invoice's due date before a charge failure counts as unpaid.
  ${p("graceDays")} integer not null default 0 check (${p("graceDays")} >= 0),
  -- The subscription closes by itself this many days after an unpaid invoice's due date.
  ${p("closeAfterDays")} integer check (${p("closeAfterDays")} is null or ${p("closeAfterDays")} >= 0),
  ${p("termsDays")} integer check (${p("termsDays")} is null or ${p("termsDays")} >= 0),
  ${p("active")} boolean not null default true,
  ${p("metadata")} jsonb not null default '{}'::jsonb,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  unique (${p("tenant")}, ${p("code")}),
  unique (${p("tenant")}, ${p("id")})
);
${lockTable(plans, { read: true })}
${readPolicy("plans", plans, p("tenant"))}

-- A plan's recurring price in one pricelist and currency, for customers whose
-- subscription names that pricelist ('' is the plan's own price).
create table if not exists ${prices} (
  ${z("tenant")} ${ctx.idType} not null,
  ${z("plan")} uuid not null references ${plans} (${p("id")}) on delete cascade,
  ${z("pricelist")} text not null default '' check (length(${z("pricelist")}) <= 100),
  ${z("currency")} char(3) not null check (${z("currency")} ~ '^[A-Z]{3}$'),
  ${money(z("price"))},
  ${z("updatedAt")} timestamptz not null default now(),
  primary key (${z("plan")}, ${z("pricelist")}, ${z("currency")})
);
create index if not exists ${index("planPrices", "tenant_idx")} on ${prices} (${z("tenant")});
${lockTable(prices, { read: true })}
${readPolicy("planPrices", prices, z("tenant"))}

-- A customer's subscription. Periods are numbered from the anchor date: period
-- n is [anchor + n intervals, anchor + n + 1 intervals), and -1 is the stub
-- before an aligned anchor. period_no is the next period to bill; next_invoice_date
-- is when it is due to be invoiced (its start when prepaid, its end when postpaid).
create table if not exists ${subs} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("plan")} uuid not null,
  -- The customer: a registered subject such as a company or contact.
  ${s("partyType")} text not null,
  ${s("partyId")} text not null,
  -- Which invoice party column the customer goes in.
  ${s("partyRole")} text not null default 'company' check (${s("partyRole")} in ('company', 'contact')),
  ${s("title")} text not null check (length(${s("title")}) between 1 and 200),
  ${s("status")} text not null default 'draft' check (${s("status")} in ('draft', 'active', 'paused', 'closed')),
  ${s("currency")} char(3) not null check (${s("currency")} ~ '^[A-Z]{3}$'),
  ${s("pricelist")} text not null default '' check (length(${s("pricelist")}) <= 100),
  ${s("billingMode")} text not null check (${s("billingMode")} in ('prepaid', 'postpaid')),
  ${s("intervalUnit")} text not null check (${s("intervalUnit")} in ('week', 'month', 'year')),
  ${s("intervalCount")} integer not null check (${s("intervalCount")} between 1 and 120),
  ${s("alignToPeriodStart")} boolean not null default false,
  ${s("startDate")} date not null,
  ${s("anchorDate")} date not null,
  ${s("periodNo")} integer not null default 0,
  -- Service resumes on this day: the next period starts no earlier.
  ${s("resumeFrom")} date,
  ${s("nextInvoiceDate")} date,
  -- The last day of service, once a termination is dated.
  ${s("endDate")} date,
  ${s("pausedAt")} timestamptz,
  ${s("resumesOn")} date,
  ${s("closedAt")} timestamptz,
  ${s("closeReason")} text check (${s("closeReason")} is null or length(${s("closeReason")}) <= 2000),
  -- A failed charge sets the flag and the run skips the subscription until it is cleared.
  ${s("inException")} boolean not null default false,
  ${s("exceptionReason")} text,
  ${s("exceptionSince")} timestamptz,
  -- Charge a saved payment method for each invoice (see the TypeScript collect()).
  ${s("autopay")} boolean not null default false,
  ${s("customerRef")} text check (${s("customerRef")} is null or length(${s("customerRef")}) <= 200),
  ${s("paymentMethodRef")} text check (${s("paymentMethodRef")} is null or length(${s("paymentMethodRef")}) <= 200),
  ${s("mandateRef")} text check (${s("mandateRef")} is null or length(${s("mandateRef")}) <= 200),
  ${s("metadata")} jsonb not null default '{}'::jsonb,
  ${s("createdBy")} uuid,
  ${s("createdAt")} timestamptz not null default now(),
  ${s("updatedAt")} timestamptz not null default now(),
  foreign key (${s("tenant")}, ${s("plan")}) references ${plans} (${p("tenant")}, ${p("id")}) on delete restrict,
  unique (${s("tenant")}, ${s("id")}),
  check (${s("endDate")} is null or ${s("endDate")} >= ${s("startDate")}),
  check (${s("status")} <> 'closed' or ${s("closedAt")} is not null)
);
create index if not exists ${index("subscriptions", "due_idx")} on ${subs} (${s("tenant")}, ${s("nextInvoiceDate")}) where ${s("status")} = 'active';
create index if not exists ${index("subscriptions", "party_idx")} on ${subs} (${s("tenant")}, ${s("partyType")}, ${s("partyId")});
create index if not exists ${index("subscriptions", "plan_idx")} on ${subs} (${s("tenant")}, ${s("plan")});
${lockTable(subs, { read: true })}
${readPolicy("subscriptions", subs, s("tenant"))}

-- What a subscription charges each period: the plan line and add-ons. A line
-- bills for the days it overlaps a period; the price is copied at the start.
create table if not exists ${lines} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("subscription")} uuid not null references ${subs} (${s("id")}) on delete cascade,
  ${l("kind")} text not null default 'addon' check (${l("kind")} in ('plan', 'addon')),
  ${l("description")} text not null check (length(${l("description")}) between 1 and 500),
  ${l("quantity")} numeric not null default 1 check (${l("quantity")} > 0),
  ${money(l("unitPrice"))},
  ${l("startsOn")} date not null,
  ${l("endsOn")} date,
  ${l("createdAt")} timestamptz not null default now(),
  check (${l("endsOn")} is null or ${l("endsOn")} >= ${l("startsOn")})
);
create index if not exists ${index("lines", ctx.naming.rename("subscription_idx"))} on ${lines} (${l("subscription")}, ${l("startsOn")});
create index if not exists ${index("lines", "tenant_idx")} on ${lines} (${l("tenant")});
${lockTable(lines, { read: true })}
${readPolicy("lines", lines, l("tenant"))}

-- One row per billed period, so a period is invoiced once however often the
-- run repeats. amount is the invoice total; recurring_amount the price of the
-- subscription's lines alone, which an index correction works from.
create table if not exists ${periods} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("subscription")} uuid not null references ${subs} (${s("id")}) on delete cascade,
  ${d("periodNo")} integer not null,
  ${d("periodStart")} date not null,
  ${d("periodEnd")} date not null,
  ${d("nominalDays")} integer not null check (${d("nominalDays")} > 0),
  -- Null for a period with nothing to charge.
  ${d("invoice")} uuid,
  ${money(d("recurringAmount"))},
  ${money(d("amount"))},
  ${d("currency")} char(3) not null,
  ${d("invoicedOn")} date not null,
  ${d("chargeStatus")} text not null default 'none' check (${d("chargeStatus")} in ('none', 'pending', 'retry', 'succeeded', 'failed', 'reversed')),
  ${d("attempts")} integer not null default 0 check (${d("attempts")} >= 0),
  ${d("nextAttemptAt")} timestamptz,
  ${d("paymentRef")} text,
  ${d("failureReason")} text,
  ${d("paidAt")} timestamptz,
  ${d("createdAt")} timestamptz not null default now(),
  unique (${d("subscription")}, ${d("periodNo")}),
  check (${d("periodEnd")} > ${d("periodStart")})
);
create index if not exists ${index("periods", "tenant_idx")} on ${periods} (${d("tenant")}, ${d("chargeStatus")}, ${d("nextAttemptAt")});
create index if not exists ${index("periods", "invoice_idx")} on ${periods} (${d("invoice")}) where ${d("invoice")} is not null;
${lockTable(periods, { read: true })}
${readPolicy("periods", periods, d("tenant"))}

-- The history of a subscription: created, renewed, expanded, paused, resumed,
-- closed, charge failed and the rest. Rows are only ever added.
create table if not exists ${events} (
  ${e("id")} uuid primary key default gen_random_uuid(),
  ${e("tenant")} ${ctx.idType} not null,
  ${e("subscription")} uuid not null references ${subs} (${s("id")}) on delete cascade,
  ${e("type")} text not null check (${e("type")} ~ '^[a-z][a-z_]{0,60}$'),
  ${e("data")} jsonb not null default '{}'::jsonb,
  ${e("actor")} uuid,
  ${e("occurredAt")} timestamptz not null default clock_timestamp()
);
create index if not exists ${index("events", ctx.naming.rename("subscription_idx"))} on ${events} (${e("subscription")}, ${e("occurredAt")});
create index if not exists ${index("events", "tenant_idx")} on ${events} (${e("tenant")}, ${e("type")});
${lockTable(events, { read: true })}
${readPolicy("events", events, e("tenant"))}

-- Every change to a live subscription, typed and dated: a price, a quantity, a
-- line added or removed, a plan switch, a termination, an upsell or an index
-- correction. A change effective later stays scheduled until a run reaches it.
create table if not exists ${changes} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("subscription")} uuid not null references ${subs} (${s("id")}) on delete cascade,
  ${c("kind")} text not null check (${c("kind")} in ('price', 'quantity', 'add_line', 'remove_line', 'plan', 'termination', 'upsell', 'index_correction')),
  ${c("effectiveOn")} date not null,
  ${c("status")} text not null default 'applied' check (${c("status")} in ('scheduled', 'applied', 'cancelled')),
  ${c("payload")} jsonb not null default '{}'::jsonb,
  -- What an upsell charged at once.
  ${money(c("amount"))},
  ${c("invoice")} uuid,
  -- The period whose invoice carries an index correction's lines.
  ${c("billedPeriod")} uuid references ${periods} (${d("id")}) on delete set null,
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("appliedAt")} timestamptz
);
create index if not exists ${index("changes", ctx.naming.rename("subscription_idx"))} on ${changes} (${c("subscription")}, ${c("effectiveOn")});
create index if not exists ${index("changes", "tenant_idx")} on ${changes} (${c("tenant")}, ${c("status")});
create index if not exists ${index("changes", "period_idx")} on ${changes} (${c("billedPeriod")}) where ${c("billedPeriod")} is not null;
${lockTable(changes, { read: true })}
${readPolicy("changes", changes, c("tenant"))}
`;
}

/** Moves the subscriptions of a merged party to the record it merged into. */
function partyMerges(ctx: BlockSqlContext): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).map(
    (subject) =>
      [
        subject.type,
        { table: `${subject.schema}.${subject.table}`, extra: {} },
      ] as const,
  );

  return subjectMergeHandler(
    ctx,
    subjects,
    moveSubjectRows(
      {
        table: ctx.table("subscriptions"),
        type: ctx.col("subscriptions", "partyType"),
        id: ctx.col("subscriptions", "partyId"),
      },
      "v_type",
    ),
  );
}

const CONTRIBUTES: BlockContributes = {
  "state-machine": (own) => {
    const { schema, name } = own.tableName("subscriptions");

    return [
      {
        name: own.naming.rename("subscription"),
        entry: {
          table: `${schema}.${name}`,
          column: own.colName("subscriptions", "status"),
          id: own.colName("subscriptions", "id"),
          idType: "uuid",
          tenant: own.colName("subscriptions", "tenant"),
          initial: "draft",
          transitions: {
            draft: ["active", "closed"],
            active: ["paused", "closed"],
            paused: ["active", "closed"],
          },
        },
      },
    ];
  },
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  if (ctx.of("invoices").mode === "custom") {
    throw new TypeError(
      "blocks.subscriptions needs the invoices tables; invoices can't be in custom mode",
    );
  }

  const { schema, name } = ctx.tableName("subscriptions");

  return `${schemaPreamble(ctx)}
-- Subscriptions for a tenant's own customers: plans with a billing period of N
-- weeks, months or years, recurring invoices issued through the invoices
-- block once per period, proration for upsells, a dated termination and a
-- final prorated period, pause and resume, and a failed-charge exception flag
-- with dunning hooks. A billing run can be a pro forma that creates nothing.
${tables(ctx)}${subscriptionsFunctions(ctx)}${subscriptionsBilling(ctx)}${partyMerges(ctx)}
${transitionTrigger({
  name: ctx.naming.rename("subscription"),
  table: `${schema}.${name}`,
  column: ctx.colName("subscriptions", "status"),
  insertCheck: true,
})}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("subscriptions", SUBSCRIPTION_RESERVED),
  ).contract;

  return [
    {
      name: "save_subscription_plan",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "set_subscription_plan_price",
      args: ["uuid", "text", "text", "bigint"],
      returns: "jsonb",
    },
    {
      name: "list_subscription_plans",
      args: ["{id}", "boolean"],
      returns: "jsonb",
    },
    {
      name: "create_subscription",
      args: ["{id}", "uuid", "text", "text", "jsonb", ...extra],
      returns: "jsonb",
    },
    { name: "activate_subscription", args: ["uuid", "date"], returns: "jsonb" },
    {
      name: "pause_subscription",
      args: ["uuid", "date", "text"],
      returns: "jsonb",
    },
    { name: "resume_subscription", args: ["uuid", "date"], returns: "jsonb" },
    {
      name: "terminate_subscription",
      args: ["uuid", "date", "text"],
      returns: "jsonb",
    },
    {
      name: "cancel_subscription_termination",
      args: ["uuid"],
      returns: "jsonb",
    },
    {
      name: "close_subscription",
      args: ["uuid", "text", "boolean"],
      returns: "jsonb",
    },
    { name: "renew_subscription", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "change_subscription", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "upsell_subscription",
      args: ["uuid", "jsonb", "date"],
      returns: "jsonb",
    },
    {
      name: "set_subscription_payment",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "clear_subscription_exception", args: ["uuid"], returns: "jsonb" },
    {
      name: "run_subscription_billing",
      args: ["{id}", "date", "boolean", "uuid", "boolean"],
      returns: "jsonb",
    },
    {
      name: "list_subscription_charges_due",
      args: ["{id}", "timestamptz", "integer"],
      returns: "jsonb",
    },
    {
      name: "record_subscription_charge",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "close_overdue_subscriptions",
      args: ["{id}", "date"],
      returns: "jsonb",
    },
    {
      name: "preview_subscription_schedule",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    { name: "subscription_metrics", args: ["{id}", "date"], returns: "jsonb" },
    { name: "get_subscription", args: ["uuid"], returns: "jsonb" },
    { name: "list_subscriptions", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "list_subscription_lines", args: ["uuid"], returns: "jsonb" },
    { name: "list_subscription_periods", args: ["uuid"], returns: "jsonb" },
    { name: "list_subscription_events", args: ["uuid"], returns: "jsonb" },
    { name: "list_subscription_changes", args: ["uuid"], returns: "jsonb" },
  ];
}

export const SUBSCRIPTIONS: BlockSqlDefinition = {
  name: "subscriptions",
  scopes: ["tenant"],
  title: "Subscriptions",
  description:
    "Subscriptions for a tenant's own customers: plans with a billing period of N weeks, months or years, recurring invoices issued once per period through the invoices block, charges to a saved payment method or mandate, proration for upsells, a dated termination with a prorated final period, pause and resume, index corrections, a pro forma run, a failed-charge exception flag with dunning hooks, and MRR and churn measures.",
  requires: [
    "memberships",
    "permissions",
    "subjects",
    "state-machine",
    "invoices",
  ],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contributes: CONTRIBUTES,
  contract,
  build,
};
