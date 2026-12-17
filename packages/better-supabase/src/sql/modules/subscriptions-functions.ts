import type { BlockSqlContext } from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the subscription reads return next to the extra columns. */
export const SUBSCRIPTION_RESERVED = ["fields"] as const;

/** The SQL fragments the subscription functions and the billing run share. */
export interface SubscriptionSql {
  readonly subs: string;
  readonly plans: string;
  readonly prices: string;
  readonly lines: string;
  readonly periods: string;
  readonly events: string;
  readonly changes: string;
  readonly s: (column: string) => string;
  readonly p: (column: string) => string;
  readonly z: (column: string) => string;
  readonly l: (column: string) => string;
  readonly d: (column: string) => string;
  readonly e: (column: string) => string;
  readonly c: (column: string) => string;
  readonly fn: (name: string) => string;
  readonly can: (tenant: string, permission: string) => string;
  readonly read: string;
  readonly manage: string;
  readonly collect: string;
  readonly forbidden: (message: string) => string;
  readonly invalid: (code: string, message: string) => string;
  readonly statusInvalid: (message: string) => string;
  readonly notFound: string;
  /**
   * The `subscriptionId` key of a result, under the subscription's configured
   * name.
   */
  readonly subscriptionId: string;
  readonly subJson: (row: string) => string;
  readonly lineJson: (row: string) => string;
  readonly periodJson: (row: string) => string;
  readonly eventJson: (row: string) => string;
  readonly changeJson: (row: string) => string;
  readonly planJson: (row: string) => string;
  readonly subRecord: (type: string, row: string, summary: string) => string;
  readonly log: (
    type: string,
    row: string,
    data: string,
    outbox?: string,
  ) => string;
  readonly extras: ReturnType<BlockSqlContext["extraColumns"]>;
}

/** Builds the fragments once per module render. */
export function subscriptionSql(ctx: BlockSqlContext): SubscriptionSql {
  const s = (column: string): string => ctx.col("subscriptions", column);
  const p = (column: string): string => ctx.col("plans", column);
  const z = (column: string): string => ctx.col("planPrices", column);
  const l = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("periods", column);
  const e = (column: string): string => ctx.col("events", column);
  const c = (column: string): string => ctx.col("changes", column);

  const subscriptionId = sqlString(
    ctx.resolved.entityNaming.rename("subscriptionId"),
  );

  const ops = moduleOperations("subscriptions");
  const extras = ctx.extraColumns("subscriptions", SUBSCRIPTION_RESERVED);
  const subs = ctx.table("subscriptions");
  const events = ctx.table("events");

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const subJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'planId', ${row}.${s("plan")}, 'partyType', ${row}.${s("partyType")},
      'partyId', ${row}.${s("partyId")}, 'partyRole', ${row}.${s("partyRole")}, 'title', ${row}.${s("title")}, 'status', ${row}.${s("status")}, 'currency', ${row}.${s("currency")},
      'pricelist', ${row}.${s("pricelist")}, 'billingMode', ${row}.${s("billingMode")}, 'intervalUnit', ${row}.${s("intervalUnit")}, 'intervalCount', ${row}.${s("intervalCount")},
      'alignToPeriodStart', ${row}.${s("alignToPeriodStart")}, 'startDate', ${row}.${s("startDate")}, 'anchorDate', ${row}.${s("anchorDate")}, 'periodNo', ${row}.${s("periodNo")},
      'nextInvoiceDate', ${row}.${s("nextInvoiceDate")}, 'endDate', ${row}.${s("endDate")}, 'pausedAt', ${row}.${s("pausedAt")}, 'resumesOn', ${row}.${s("resumesOn")},
      'closedAt', ${row}.${s("closedAt")}, 'closeReason', ${row}.${s("closeReason")}, 'inException', ${row}.${s("inException")}, 'exceptionReason', ${row}.${s("exceptionReason")},
      'exceptionSince', ${row}.${s("exceptionSince")}, 'autopay', ${row}.${s("autopay")}, 'customerRef', ${row}.${s("customerRef")}, 'paymentMethodRef', ${row}.${s("paymentMethodRef")},
      'mandateRef', ${row}.${s("mandateRef")}, 'recurringAmount', (select coalesce(sum(round(y.${l("quantity")} * y.${l("unitPrice")})), 0)::bigint from ${ctx.table("lines")} y
        where y.${l("subscription")} = ${row}.${s("id")} and y.${l("startsOn")} <= current_date and (y.${l("endsOn")} is null or y.${l("endsOn")} >= current_date))::text,
      'metadata', ${row}.${s("metadata")}, 'createdBy', ${row}.${s("createdBy")}, 'createdAt', ${row}.${s("createdAt")}, 'updatedAt', ${row}.${s("updatedAt")}${extraFieldsJson(row, extras)})`;

  const planJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}, 'code', ${row}.${p("code")}, 'name', ${row}.${p("name")},
      'description', ${row}.${p("description")}, 'currency', ${row}.${p("currency")}, 'price', ${row}.${p("price")}::text, 'intervalUnit', ${row}.${p("intervalUnit")},
      'intervalCount', ${row}.${p("intervalCount")}, 'billingMode', ${row}.${p("billingMode")}, 'alignToPeriodStart', ${row}.${p("alignToPeriodStart")},
      'graceDays', ${row}.${p("graceDays")}, 'closeAfterDays', ${row}.${p("closeAfterDays")}, 'termsDays', ${row}.${p("termsDays")}, 'active', ${row}.${p("active")},
      'prices', coalesce((select jsonb_agg(jsonb_build_object('pricelist', y.${z("pricelist")}, 'currency', y.${z("currency")}, 'price', y.${z("price")}::text) order by y.${z("pricelist")}, y.${z("currency")})
        from ${ctx.table("planPrices")} y where y.${z("plan")} = ${row}.${p("id")}), '[]'::jsonb),
      'metadata', ${row}.${p("metadata")}, 'createdAt', ${row}.${p("createdAt")}, 'updatedAt', ${row}.${p("updatedAt")})`;

  const lineJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${l("id")}, 'organizationId', ${row}.${l("tenant")}, ${subscriptionId}, ${row}.${l("subscription")}, 'kind', ${row}.${l("kind")},
      'description', ${row}.${l("description")}, 'quantity', ${row}.${l("quantity")}::text, 'unitPrice', ${row}.${l("unitPrice")}::text,
      'startsOn', ${row}.${l("startsOn")}, 'endsOn', ${row}.${l("endsOn")}, 'createdAt', ${row}.${l("createdAt")})`;

  const periodJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${d("id")}, 'organizationId', ${row}.${d("tenant")}, ${subscriptionId}, ${row}.${d("subscription")}, 'periodNo', ${row}.${d("periodNo")},
      'periodStart', ${row}.${d("periodStart")}, 'periodEnd', ${row}.${d("periodEnd")}, 'nominalDays', ${row}.${d("nominalDays")}, 'invoiceId', ${row}.${d("invoice")},
      'recurringAmount', ${row}.${d("recurringAmount")}::text, 'amount', ${row}.${d("amount")}::text, 'currency', ${row}.${d("currency")}, 'invoicedOn', ${row}.${d("invoicedOn")},
      'chargeStatus', ${row}.${d("chargeStatus")}, 'attempts', ${row}.${d("attempts")}, 'nextAttemptAt', ${row}.${d("nextAttemptAt")}, 'paymentRef', ${row}.${d("paymentRef")},
      'failureReason', ${row}.${d("failureReason")}, 'paidAt', ${row}.${d("paidAt")}, 'createdAt', ${row}.${d("createdAt")})`;

  const eventJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${e("id")}, 'organizationId', ${row}.${e("tenant")}, ${subscriptionId}, ${row}.${e("subscription")}, 'type', ${row}.${e("type")},
      'data', ${row}.${e("data")}, 'actorId', ${row}.${e("actor")}, 'occurredAt', ${row}.${e("occurredAt")})`;

  const changeJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, ${subscriptionId}, ${row}.${c("subscription")}, 'kind', ${row}.${c("kind")},
      'effectiveOn', ${row}.${c("effectiveOn")}, 'status', ${row}.${c("status")}, 'payload', ${row}.${c("payload")}, 'amount', ${row}.${c("amount")}::text,
      'currency', (select q.${s("currency")} from ${ctx.table("subscriptions")} q where q.${s("id")} = ${row}.${c("subscription")}),
      'invoiceId', ${row}.${c("invoice")}, 'createdBy', ${row}.${c("createdBy")}, 'createdAt', ${row}.${c("createdAt")}, 'appliedAt', ${row}.${c("appliedAt")})`;

  const subRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${s("tenant")}, 'id', ${row}.${s("id")}, 'planId', ${row}.${s("plan")}, 'partyType', ${row}.${s("partyType")}, 'partyId', ${row}.${s("partyId")}, 'status', ${row}.${s("status")}, 'currency', ${row}.${s("currency")}, 'inException', ${row}.${s("inException")})`,
      subject: `'subscriptions/' || ${row}.${s("id")}::text`,
      tenant: `${row}.${s("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription",
        recordId: `${row}.${s("id")}::text`,
        targetLabel: `${row}.${s("title")}`,
        summary: `'${summary}'`,
      },
    });

  // Adds a row to the subscription's history and, with an outbox record, the
  // event for it. `data` is a jsonb expression.
  const log = (type: string, row: string, data: string, outbox = ""): string =>
    `insert into ${events} (${e("tenant")}, ${e("subscription")}, ${e("type")}, ${e("data")}, ${e("actor")})
    values (${row}.${s("tenant")}, ${row}.${s("id")}, '${type}', ${data}, auth.uid());${outbox === "" ? "" : `\n    ${outbox}`}`;

  return {
    subs,
    plans: ctx.table("plans"),
    prices: ctx.table("planPrices"),
    lines: ctx.table("lines"),
    periods: ctx.table("periods"),
    events,
    changes: ctx.table("changes"),
    s,
    p,
    z,
    l,
    d,
    e,
    c,
    fn: (name) => ctx.fn(name),
    can,
    read: ctx.permission("read", ops.read),
    manage: ctx.permission("manage", ops.manage),
    collect: ctx.permission("collect", ops.collect),
    forbidden: (message) => fail("SUBSCRIPTIONS_FORBIDDEN", message),
    invalid: (code, message) => fail(code, message, "22023"),
    statusInvalid: (message) =>
      conflict("SUBSCRIPTION_STATUS_INVALID", message),
    notFound: fail(
      "SUBSCRIPTION_NOT_FOUND",
      "no such subscription you can read",
      "P0002",
    ),
    subscriptionId,
    subJson,
    lineJson,
    periodJson,
    eventJson,
    changeJson,
    planJson,
    subRecord,
    log,
    extras,
  };
}

/** The subscriptions module's plan, lifecycle and read functions. */
export function subscriptionsFunctions(ctx: BlockSqlContext): string {
  const k = subscriptionSql(ctx);
  const { subs, plans, prices, lines, periods, events, changes } = k;
  const { s, p, z, l, d, e, c, fn, can, read, manage, collect } = k;
  const idType = ctx.idType;
  const extra = extraFieldsArg(k.extras);

  const planRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${p("tenant")}, 'id', ${row}.${p("id")}, 'code', ${row}.${p("code")}, 'intervalUnit', ${row}.${p("intervalUnit")}, 'intervalCount', ${row}.${p("intervalCount")}, 'billingMode', ${row}.${p("billingMode")}, 'currency', ${row}.${p("currency")}, 'price', ${row}.${p("price")}::text, 'active', ${row}.${p("active")})`,
      subject: `'subscription-plans/' || ${row}.${p("id")}::text`,
      tenant: `${row}.${p("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription_plan",
        recordId: `${row}.${p("id")}::text`,
        targetLabel: `${row}.${p("name")}`,
        summary: `'${summary}'`,
      },
    });

  const getSub = (id: string, permission: string, lock = false): string => `
  select * into v_row from ${subs} x where x.${s("id")} = ${id}${lock ? " for update" : ""};
  if not found or not ${can(`v_row.${s("tenant")}`, permission)} then
    ${k.notFound}
  end if;`;

  const hooks = (
    name: string,
    ...args: readonly (readonly [string, string])[]
  ) => ctx.hook(name, args);

  const terminating = `
  if v_row.${s("endDate")} is not null then
    ${conflict("SUBSCRIPTION_TERMINATING", "a subscription with a dated termination takes no price or line change; cancel the termination first")}
  end if;`;

  const subList = {
    name: "list_subscriptions",
    from: subs,
    alias: "x",
    where: [
      `x.${s("tenant")} = list_subscriptions.tenant`,
      filterAny("status", `x.${s("status")}`),
      filterAny("planId", `x.${s("plan")}`, "uuid"),
      filterAny("partyType", `x.${s("partyType")}`),
      filterAny("partyId", `x.${s("partyId")}`),
      filterAny("inException", `x.${s("inException")}`, "boolean"),
      `(v_search is null or x.${s("title")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${s("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${s("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
      ],
      nextInvoiceDate: [
        { expr: `x.${s("nextInvoiceDate")}`, dir: "asc", type: "date" },
        { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      status: `x.${s("status")}`,
      planId: `x.${s("plan")}`,
      inException: `x.${s("inException")}`,
    },
    rowJson: k.subJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) =>
      fail("SUBSCRIPTION_INVALID", message, "22023"),
  } as const;

  return `
-- Creates or updates a plan. item: { id (to update), code, name, description,
-- currency, price (minor units per period), intervalUnit (week, month, year),
-- intervalCount, billingMode (prepaid, postpaid), alignToPeriodStart, graceDays,
-- closeAfterDays, termsDays, active, metadata, expectedVersion (the plan's
-- updatedAt as the caller read it, for an update) }. A plan change never touches
-- subscriptions that already run: their lines copied the price.
create or replace function ${fn("save_subscription_plan")}(tenant ${idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_subscription_plan.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_row ${plans}%rowtype;
  v_created boolean := false;
begin
  if not ${can("save_subscription_plan.tenant", manage)} then
    ${k.forbidden("not allowed to manage subscriptions")}
  end if;
  if v_id is null then
    insert into ${plans} (${p("tenant")}, ${p("code")}, ${p("name")}, ${p("currency")}, ${p("price")})
    values (save_subscription_plan.tenant, lower(trim(v_item ->> 'code')), trim(v_item ->> 'name'), v_item ->> 'currency', coalesce((v_item ->> 'price')::bigint, 0))
    returning * into v_row;
    v_created := true;
  else
    ${loadRecordUnguarded(`select * into v_row from ${plans} x where x.${p("id")} = v_id and x.${p("tenant")} = save_subscription_plan.tenant for update;`, fail("SUBSCRIPTION_PLAN_NOT_FOUND", "no such subscription plan", "P0002"), "organization argument", 4)}
    -- expectedVersion is the updatedAt the caller read.
    if v_item ? 'expectedVersion' and v_row.${p("updatedAt")} is distinct from (v_item ->> 'expectedVersion')::timestamptz then
      ${fail(STALE_WRITE, "the subscription plan changed since it was read", STALE_WRITE_SQLSTATE)}
    end if;
  end if;
  update ${plans} x set
      ${p("code")} = coalesce(lower(nullif(trim(v_item ->> 'code'), '')), x.${p("code")}),
      ${p("name")} = coalesce(nullif(trim(v_item ->> 'name'), ''), x.${p("name")}),
      ${p("description")} = case when v_item ? 'description' then nullif(v_item ->> 'description', '') else x.${p("description")} end,
      ${p("currency")} = coalesce(v_item ->> 'currency', x.${p("currency")}),
      ${p("price")} = coalesce((v_item ->> 'price')::bigint, x.${p("price")}),
      ${p("intervalUnit")} = coalesce(v_item ->> 'intervalUnit', x.${p("intervalUnit")}),
      ${p("intervalCount")} = coalesce((v_item ->> 'intervalCount')::integer, x.${p("intervalCount")}),
      ${p("billingMode")} = coalesce(v_item ->> 'billingMode', x.${p("billingMode")}),
      ${p("alignToPeriodStart")} = coalesce((v_item ->> 'alignToPeriodStart')::boolean, x.${p("alignToPeriodStart")}),
      ${p("graceDays")} = coalesce((v_item ->> 'graceDays')::integer, x.${p("graceDays")}),
      ${p("closeAfterDays")} = case when v_item ? 'closeAfterDays' then (v_item ->> 'closeAfterDays')::integer else x.${p("closeAfterDays")} end,
      ${p("termsDays")} = case when v_item ? 'termsDays' then (v_item ->> 'termsDays')::integer else x.${p("termsDays")} end,
      ${p("active")} = coalesce((v_item ->> 'active')::boolean, x.${p("active")}),
      ${p("metadata")} = coalesce(v_item -> 'metadata', x.${p("metadata")}),
      ${p("updatedAt")} = now()
    where x.${p("id")} = v_row.${p("id")}
    returning * into v_row;
  if v_created then
    ${planRecord("subscription_plan.created", "v_row", "created a subscription plan")}
  else
    ${planRecord("subscription_plan.updated", "v_row", "updated a subscription plan")}
  end if;
  return ${k.planJson("v_row")};
exception
  when unique_violation then
    ${k.invalid("SUBSCRIPTION_PLAN_INVALID", "a plan code is used once per organization")}
  when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
    ${k.invalid("SUBSCRIPTION_PLAN_INVALID", "a plan needs a lowercase code, a name, a currency code, a price of zero or more and a period of weeks, months or years")}
end;
$$;
${userGrant(`${fn("save_subscription_plan")}(${idType}, jsonb)`)}

-- Sets a plan's recurring price in one pricelist and currency. The pricelist
-- '' is the plan's own price list for other currencies.
create or replace function ${fn("set_subscription_plan_price")}(plan_id uuid, pricelist text, currency text, price bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_plan ${plans}%rowtype;
begin
  select * into v_plan from ${plans} x where x.${p("id")} = set_subscription_plan_price.plan_id;
  if not found or not ${can(`v_plan.${p("tenant")}`, manage)} then
    ${fail("SUBSCRIPTION_PLAN_NOT_FOUND", "no such subscription plan you can manage", "P0002")}
  end if;
  insert into ${prices} (${z("tenant")}, ${z("plan")}, ${z("pricelist")}, ${z("currency")}, ${z("price")})
  values (v_plan.${p("tenant")}, v_plan.${p("id")}, coalesce(trim(set_subscription_plan_price.pricelist), ''), upper(set_subscription_plan_price.currency), set_subscription_plan_price.price)
  on conflict (${z("plan")}, ${z("pricelist")}, ${z("currency")}) do update
    set ${z("price")} = excluded.${z("price")}, ${z("updatedAt")} = now();
  select * into v_plan from ${plans} x where x.${p("id")} = v_plan.${p("id")};
  return ${k.planJson("v_plan")};
exception
  when check_violation or invalid_text_representation or numeric_value_out_of_range or not_null_violation then
    ${k.invalid("SUBSCRIPTION_PLAN_INVALID", "a price is zero or more, in a currency code")}
end;
$$;
${userGrant(`${fn("set_subscription_plan_price")}(uuid, text, text, bigint)`)}

create or replace function ${fn("list_subscription_plans")}(tenant ${idType}, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_subscription_plans.tenant", read)} then
    ${k.forbidden("not allowed to read subscriptions")}
  end if;
  return (
    select coalesce(jsonb_agg(${k.planJson("x")} order by x.${p("code")}), '[]'::jsonb)
    from ${plans} x
    where x.${p("tenant")} = list_subscription_plans.tenant
      and (coalesce(list_subscription_plans.include_inactive, false) or x.${p("active")})
  );
end;
$$;
${userGrant(`${fn("list_subscription_plans")}(${idType}, boolean)`)}

-- Creates a draft subscription to a plan for a party and copies the plan's
-- price into its first line. options: title, startDate, quantity, pricelist,
-- currency, partyRole (company or contact, the invoice column the customer
-- goes in), autopay, customerRef, paymentMethodRef, mandateRef, metadata,
-- endDate and addons ([{ description, quantity, unitPrice }]).
${extra.drop(fn("create_subscription"), `${idType}, uuid, text, text, jsonb`)}
create or replace function ${fn("create_subscription")}(tenant ${idType}, plan_id uuid, party_type text, party_id text, options jsonb default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_subscription.options, '{}'::jsonb);
  v_plan ${plans}%rowtype;
  v_row ${subs}%rowtype;
  v_start date := coalesce((v_options ->> 'startDate')::date, current_date);
  v_currency text;
  v_pricelist text := coalesce(trim(v_options ->> 'pricelist'), '');
  v_price bigint;
  v_anchor date;
  v_addon jsonb;
begin
  if not ${can("create_subscription.tenant", manage)} then
    ${k.forbidden("not allowed to manage subscriptions")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_plan from ${plans} x
    where x.${p("id")} = create_subscription.plan_id and x.${p("tenant")} = create_subscription.tenant and x.${p("active")};`,
    k.invalid(
      "SUBSCRIPTION_PLAN_INVALID",
      "the plan is unknown, inactive or not in this organization",
    ),
    "organization argument",
  )}
  if create_subscription.party_type is null or create_subscription.party_id is null
    or not ${subjectInTenant(ctx, "create_subscription.party_type", "create_subscription.party_id", "create_subscription.tenant")} then
    ${k.invalid("SUBSCRIPTION_PARTY_INVALID", "the customer is unknown or not in this organization")}
  end if;
  v_currency := upper(coalesce(v_options ->> 'currency', v_plan.${p("currency")}));
  select y.${z("price")} into v_price from ${prices} y
    where y.${z("plan")} = v_plan.${p("id")} and y.${z("pricelist")} = v_pricelist and y.${z("currency")} = v_currency;
  if v_price is null then
    if v_currency <> v_plan.${p("currency")} then
      ${k.invalid("SUBSCRIPTION_PRICE_MISSING", "the plan has no price in this currency; set one with set_subscription_plan_price")}
    end if;
    v_price := v_plan.${p("price")};
  end if;
  v_anchor := ${fn("subscription_anchor")}(v_start, v_plan.${p("intervalUnit")}, v_plan.${p("alignToPeriodStart")});
  ${hooks("before_subscription_create", [idType, "create_subscription.tenant"], ["uuid", "create_subscription.plan_id"])}
  insert into ${subs} (${s("tenant")}, ${s("plan")}, ${s("partyType")}, ${s("partyId")}, ${s("partyRole")}, ${s("title")}, ${s("currency")}, ${s("pricelist")},
    ${s("billingMode")}, ${s("intervalUnit")}, ${s("intervalCount")}, ${s("alignToPeriodStart")}, ${s("startDate")}, ${s("anchorDate")}, ${s("periodNo")}, ${s("endDate")},
    ${s("autopay")}, ${s("customerRef")}, ${s("paymentMethodRef")}, ${s("mandateRef")}, ${s("metadata")}, ${s("createdBy")})
  values (create_subscription.tenant, v_plan.${p("id")}, create_subscription.party_type, create_subscription.party_id, coalesce(v_options ->> 'partyRole', 'company'),
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_plan.${p("name")}, 190)), v_currency, v_pricelist,
    v_plan.${p("billingMode")}, v_plan.${p("intervalUnit")}, v_plan.${p("intervalCount")}, v_plan.${p("alignToPeriodStart")}, v_start, v_anchor,
    case when v_anchor > v_start then -1 else 0 end, (v_options ->> 'endDate')::date,
    coalesce((v_options ->> 'autopay')::boolean, false), nullif(v_options ->> 'customerRef', ''), nullif(v_options ->> 'paymentMethodRef', ''), nullif(v_options ->> 'mandateRef', ''),
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;${writeExtraColumns(subs, k.extras, "create_subscription.fields", `x.${s("id")} = v_row.${s("id")}`, "v_row")}
  insert into ${lines} (${l("tenant")}, ${l("subscription")}, ${l("kind")}, ${l("description")}, ${l("quantity")}, ${l("unitPrice")}, ${l("startsOn")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, 'plan', v_plan.${p("name")}, coalesce((v_options ->> 'quantity')::numeric, 1), v_price, v_start);
  for v_addon in select a.value from jsonb_array_elements(coalesce(v_options -> 'addons', '[]'::jsonb)) a loop
    insert into ${lines} (${l("tenant")}, ${l("subscription")}, ${l("kind")}, ${l("description")}, ${l("quantity")}, ${l("unitPrice")}, ${l("startsOn")})
    values (v_row.${s("tenant")}, v_row.${s("id")}, 'addon', trim(v_addon ->> 'description'), coalesce((v_addon ->> 'quantity')::numeric, 1), (v_addon ->> 'unitPrice')::bigint, v_start);
  end loop;
  ${k.log("created", "v_row", `jsonb_build_object('planId', v_plan.${p("id")})`, k.subRecord("subscription.created", "v_row", "created a subscription"))}
  ${hooks("after_subscription_create", ["uuid", `v_row.${s("id")}`])}
  return ${k.subJson("v_row")};
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    ${k.invalid("SUBSCRIPTION_INVALID", "a subscription needs a plan, a customer, valid dates, a quantity above zero and add-on prices of zero or more")}
end;
$$;
${userGrant(`${fn("create_subscription")}(${idType}, uuid, text, text, jsonb${extra.type})`)}

-- Starts a draft: its first period is due from start_date (or from on, which
-- moves the start).
create or replace function ${fn("activate_subscription")}(subscription_id uuid, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_start date;
  v_anchor date;
begin${getSub("activate_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} <> 'draft' then
    ${k.statusInvalid("only a draft subscription can be activated")}
  end if;
  v_start := coalesce(activate_subscription.on_date, v_row.${s("startDate")});
  v_anchor := ${fn("subscription_anchor")}(v_start, v_row.${s("intervalUnit")}, v_row.${s("alignToPeriodStart")});
  update ${subs} x set ${s("status")} = 'active', ${s("startDate")} = v_start, ${s("anchorDate")} = v_anchor,
      ${s("periodNo")} = case when v_anchor > v_start then -1 else 0 end, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")};
  update ${lines} y set ${l("startsOn")} = v_start
    where y.${l("subscription")} = v_row.${s("id")} and y.${l("startsOn")} = v_row.${s("startDate")};
  perform ${fn("subscription_refresh")}(v_row.${s("id")});
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log("activated", "v_row", `jsonb_build_object('startDate', v_row.${s("startDate")})`, k.subRecord("subscription.activated", "v_row", "activated a subscription"))}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("activate_subscription")}(uuid, date)`)}

-- Stops the billing run for a subscription. It bills nothing while paused;
-- on_date says when it resumes, for the record.
create or replace function ${fn("pause_subscription")}(subscription_id uuid, resume_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
begin${getSub("pause_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} <> 'active' then
    ${k.statusInvalid("only an active subscription can be paused")}
  end if;
  update ${subs} x set ${s("status")} = 'paused', ${s("pausedAt")} = now(), ${s("resumesOn")} = pause_subscription.resume_on, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${k.log("paused", "v_row", `jsonb_strip_nulls(jsonb_build_object('resumeOn', pause_subscription.resume_on, 'reason', nullif(trim(pause_subscription.reason), '')))`, k.subRecord("subscription.paused", "v_row", "paused a subscription"))}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("pause_subscription")}(uuid, date, text)`)}

-- Resumes a paused subscription: billing continues from on_date (today by
-- default). The days between the last billed period and then are not billed.
create or replace function ${fn("resume_subscription")}(subscription_id uuid, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_from date := coalesce(resume_subscription.on_date, current_date);
begin${getSub("resume_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} <> 'paused' then
    ${k.statusInvalid("only a paused subscription can be resumed")}
  end if;
  update ${subs} x set ${s("status")} = 'active', ${s("pausedAt")} = null, ${s("resumesOn")} = null,
      ${s("resumeFrom")} = v_from, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")};
  perform ${fn("subscription_refresh")}(v_row.${s("id")});
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log("resumed", "v_row", `jsonb_build_object('resumeFrom', v_from)`, k.subRecord("subscription.resumed", "v_row", "resumed a subscription"))}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("resume_subscription")}(uuid, date)`)}

-- Dates the end of the subscription: end_date is its last day of service. The
-- billing run invoices the full periods up to it and a prorated final period,
-- then closes it. A dated termination refuses later price and line changes.
create or replace function ${fn("terminate_subscription")}(subscription_id uuid, end_date date, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
  v_change ${changes}%rowtype;
begin${getSub("terminate_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} not in ('active', 'paused') then
    ${k.statusInvalid("only an active or paused subscription can be terminated")}
  end if;
  if terminate_subscription.end_date is null or terminate_subscription.end_date < v_row.${s("startDate")} then
    ${k.invalid("SUBSCRIPTION_END_INVALID", "the last day of service is on or after the start date")}
  end if;
  update ${changes} y set ${c("status")} = 'cancelled' where y.${c("subscription")} = v_row.${s("id")} and y.${c("kind")} = 'termination' and y.${c("status")} = 'applied';
  update ${subs} x set ${s("endDate")} = terminate_subscription.end_date, ${s("closeReason")} = nullif(trim(terminate_subscription.reason), ''), ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")};
  insert into ${changes} (${c("tenant")}, ${c("subscription")}, ${c("kind")}, ${c("effectiveOn")}, ${c("status")}, ${c("payload")}, ${c("createdBy")}, ${c("appliedAt")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, 'termination', terminate_subscription.end_date, 'applied',
    jsonb_strip_nulls(jsonb_build_object('endDate', terminate_subscription.end_date, 'reason', nullif(trim(terminate_subscription.reason), ''))), auth.uid(), now())
  returning * into v_change;
  perform ${fn("subscription_refresh")}(v_row.${s("id")});
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log(
    "end_scheduled",
    "v_row",
    `jsonb_build_object('endDate', terminate_subscription.end_date)`,
    ctx.record({
      type: "subscription.end_scheduled",
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'changeId', v_change.${c("id")}, 'kind', 'termination', 'effectiveOn', terminate_subscription.end_date, 'amount', '0', 'currency', v_row.${s("currency")})`,
      subject: `'subscriptions/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `v_row.${s("title")}`,
        summary: "'dated the end of a subscription'",
      },
    }),
  )}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("terminate_subscription")}(uuid, date, text)`)}

-- Takes back a dated termination.
create or replace function ${fn("cancel_subscription_termination")}(subscription_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
begin${getSub("cancel_subscription_termination.subscription_id", manage, true)}
  if v_row.${s("status")} = 'closed' or v_row.${s("endDate")} is null then
    ${k.statusInvalid("only a subscription with a dated termination that has not closed can take it back")}
  end if;
  update ${changes} y set ${c("status")} = 'cancelled' where y.${c("subscription")} = v_row.${s("id")} and y.${c("kind")} = 'termination' and y.${c("status")} = 'applied';
  update ${subs} x set ${s("endDate")} = null, ${s("closeReason")} = null, ${s("updatedAt")} = now() where x.${s("id")} = v_row.${s("id")};
  perform ${fn("subscription_refresh")}(v_row.${s("id")});
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log("termination_cancelled", "v_row", "'{}'::jsonb")}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("cancel_subscription_termination")}(uuid)`)}

-- Closes a subscription now, with a reason. A subscription must be invoiced up
-- to today before it closes (SUBSCRIPTION_UNBILLED) unless force is set.
create or replace function ${fn("close_subscription")}(subscription_id uuid, reason text default null, force boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
begin${getSub("close_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} = 'closed' then
    ${k.statusInvalid("the subscription is already closed")}
  end if;
  if v_row.${s("status")} = 'active' and v_row.${s("nextInvoiceDate")} is not null and v_row.${s("nextInvoiceDate")} <= current_date
    and not coalesce(close_subscription.force, false) then
    ${conflict("SUBSCRIPTION_UNBILLED", "the subscription has periods to invoice; run the billing first or force the close")}
  end if;
  ${hooks("before_subscription_close", ["uuid", `v_row.${s("id")}`])}
  update ${subs} x set ${s("status")} = 'closed', ${s("closedAt")} = now(), ${s("closeReason")} = coalesce(nullif(trim(close_subscription.reason), ''), x.${s("closeReason")}),
      ${s("nextInvoiceDate")} = null, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${k.log("closed", "v_row", `jsonb_strip_nulls(jsonb_build_object('reason', v_row.${s("closeReason")}))`, k.subRecord("subscription.closed", "v_row", "closed a subscription"))}
  ${hooks("after_subscription_close", ["uuid", `v_row.${s("id")}`])}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("close_subscription")}(uuid, text, boolean)`)}

-- Renews a running subscription: clears a dated termination or sets a new one
-- (options.endDate), switches to options.planId (the same period length) and,
-- with options.reprice, copies the plan's current price into the plan line.
-- Returns the subscription and the schedule of its next three periods.
create or replace function ${fn("renew_subscription")}(subscription_id uuid, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(renew_subscription.options, '{}'::jsonb);
  v_row ${subs}%rowtype;
  v_plan ${plans}%rowtype;
  v_price bigint;
begin${getSub("renew_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} not in ('active', 'paused') then
    ${k.statusInvalid("only an active or paused subscription can be renewed")}
  end if;
  select * into v_plan from ${plans} x where x.${p("id")} = coalesce(nullif(v_options ->> 'planId', '')::uuid, v_row.${s("plan")}) and x.${p("tenant")} = v_row.${s("tenant")};
  if not found or (v_plan.${p("intervalUnit")}, v_plan.${p("intervalCount")}) is distinct from (v_row.${s("intervalUnit")}, v_row.${s("intervalCount")}) then
    ${k.invalid("SUBSCRIPTION_PLAN_INVALID", "a renewal keeps the period length: the plan is unknown or bills in another interval")}
  end if;
  if v_plan.${p("id")} <> v_row.${s("plan")} or coalesce((v_options ->> 'reprice')::boolean, false) then
    select coalesce((select y.${z("price")} from ${prices} y where y.${z("plan")} = v_plan.${p("id")} and y.${z("pricelist")} = v_row.${s("pricelist")} and y.${z("currency")} = v_row.${s("currency")}),
      case when v_plan.${p("currency")} = v_row.${s("currency")} then v_plan.${p("price")} end) into v_price;
    if v_price is null then
      ${k.invalid("SUBSCRIPTION_PRICE_MISSING", "the plan has no price in the subscription's currency")}
    end if;
    update ${lines} y set ${l("unitPrice")} = v_price, ${l("description")} = v_plan.${p("name")}
      where y.${l("subscription")} = v_row.${s("id")} and y.${l("kind")} = 'plan' and y.${l("endsOn")} is null;
  end if;
  update ${changes} y set ${c("status")} = 'cancelled' where y.${c("subscription")} = v_row.${s("id")} and y.${c("kind")} = 'termination' and y.${c("status")} = 'applied';
  update ${subs} x set ${s("plan")} = v_plan.${p("id")}, ${s("endDate")} = (v_options ->> 'endDate')::date, ${s("closeReason")} = null,
      ${s("billingMode")} = coalesce(v_options ->> 'billingMode', x.${s("billingMode")}), ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")};
  perform ${fn("subscription_refresh")}(v_row.${s("id")});
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log("renewed", "v_row", `jsonb_strip_nulls(jsonb_build_object('planId', v_row.${s("plan")}, 'endDate', v_row.${s("endDate")}))`, k.subRecord("subscription.renewed", "v_row", "renewed a subscription"))}
  return ${k.subJson("v_row")} || jsonb_build_object('schedule', ${fn("preview_subscription_schedule")}(v_row.${s("id")}, 3));
exception
  when invalid_text_representation or datetime_field_overflow or invalid_datetime_format or check_violation then
    ${k.invalid("SUBSCRIPTION_INVALID", "a renewal takes a plan, an end date and a billing mode that are valid")}
end;
$$;
${userGrant(`${fn("renew_subscription")}(uuid, jsonb)`)}

-- Records a change to a live subscription. change: { kind, effectiveOn,
-- lineId, quantity, unitPrice, percentBps, description, planId }, with kind
-- price (a line's unitPrice, or percentBps on every line), quantity (a line's
-- quantity), add_line, remove_line, plan or index_correction (percentBps on
-- every line from effectiveOn, with correction lines for the periods already
-- invoiced since). A change effective later stays scheduled until a billing
-- run reaches it. A subscription with a dated termination refuses all but
-- remove_line (SUBSCRIPTION_TERMINATING).
create or replace function ${fn("change_subscription")}(subscription_id uuid, change jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_change jsonb := coalesce(change_subscription.change, '{}'::jsonb);
  v_kind text := v_change ->> 'kind';
  v_on date := coalesce((v_change ->> 'effectiveOn')::date, current_date);
  v_row ${subs}%rowtype;
  v_new ${changes}%rowtype;
  v_status text;
begin${getSub("change_subscription.subscription_id", manage, true)}
  if v_kind is null or v_kind not in ('price', 'quantity', 'add_line', 'remove_line', 'plan', 'index_correction') then
    ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "a change is a price, quantity, add_line, remove_line, plan or index_correction")}
  end if;
  if v_row.${s("status")} = 'closed' then
    ${k.statusInvalid("a closed subscription takes no change")}
  end if;
  if v_kind <> 'remove_line' then${terminating}
  end if;
  v_status := case when v_on > current_date and v_kind <> 'index_correction' then 'scheduled' else 'applied' end;
  insert into ${changes} (${c("tenant")}, ${c("subscription")}, ${c("kind")}, ${c("effectiveOn")}, ${c("status")}, ${c("payload")}, ${c("createdBy")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, v_kind, v_on, 'scheduled', v_change - 'kind' - 'effectiveOn', auth.uid())
  returning * into v_new;
  if v_status = 'applied' then
    perform ${fn("subscription_apply_change")}(v_new.${c("id")});
    select * into v_new from ${changes} y where y.${c("id")} = v_new.${c("id")};
  end if;
  select * into v_row from ${subs} x where x.${s("id")} = v_row.${s("id")};
  ${k.log(
    "changed",
    "v_row",
    `jsonb_build_object('changeId', v_new.${c("id")}, 'kind', v_kind, 'effectiveOn', v_on)`,
    ctx.record({
      type: "subscription.changed",
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'changeId', v_new.${c("id")}, 'kind', v_kind, 'effectiveOn', v_on, 'amount', v_new.${c("amount")}::text, 'currency', v_row.${s("currency")})`,
      subject: `'subscriptions/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `v_row.${s("title")}`,
        summary: "'changed a subscription'",
      },
    }),
  )}
  return ${k.changeJson("v_new")};
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "a change names valid dates, prices of zero or more, quantities above zero and lines of this subscription")}
end;
$$;
${userGrant(`${fn("change_subscription")}(uuid, jsonb)`)}

-- Adds a line to a running subscription from on_date (today by default). When
-- a period covering that day is already invoiced, the rest of it is charged
-- at once in proportion to its days; otherwise the next invoice carries it.
-- line: { description, quantity, unitPrice }.
create or replace function ${fn("upsell_subscription")}(subscription_id uuid, line jsonb, on_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_line jsonb := coalesce(upsell_subscription.line, '{}'::jsonb);
  v_on date := coalesce(upsell_subscription.on_date, current_date);
  v_row ${subs}%rowtype;
  v_period ${periods}%rowtype;
  v_new ${changes}%rowtype;
  v_inserted ${lines}%rowtype;
  v_days integer;
  v_unit bigint;
  v_invoice record;
  v_invoice_id uuid;
  v_amount bigint := 0;
begin${getSub("upsell_subscription.subscription_id", manage, true)}
  if v_row.${s("status")} <> 'active' then
    ${k.statusInvalid("only an active subscription can be upsold")}
  end if;${terminating}
  if nullif(trim(v_line ->> 'description'), '') is null or (v_line ->> 'unitPrice') is null then
    ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "an upsell line needs a description and a unit price")}
  end if;
  insert into ${lines} (${l("tenant")}, ${l("subscription")}, ${l("kind")}, ${l("description")}, ${l("quantity")}, ${l("unitPrice")}, ${l("startsOn")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, 'addon', trim(v_line ->> 'description'), coalesce((v_line ->> 'quantity')::numeric, 1), (v_line ->> 'unitPrice')::bigint, v_on)
  returning * into v_inserted;
  select * into v_period from ${periods} y
    where y.${d("subscription")} = v_row.${s("id")} and y.${d("invoice")} is not null and y.${d("periodStart")} <= v_on and y.${d("periodEnd")} > v_on
    order by y.${d("periodNo")} desc limit 1;
  if found then
    v_days := v_period.${d("periodEnd")} - v_on;
    v_unit := case when v_days >= v_period.${d("nominalDays")} then v_inserted.${l("unitPrice")}
      else round(v_inserted.${l("unitPrice")}::numeric * v_days / v_period.${d("nominalDays")})::bigint end;
    if v_unit > 0 then
      select * into v_invoice from ${fn("subscription_invoice")}(v_row.${s("id")},
        jsonb_build_array(jsonb_build_object('description', v_inserted.${l("description")} || ' (' || v_days || ' of ' || v_period.${d("nominalDays")} || ' days)',
          'quantity', v_inserted.${l("quantity")}::text, 'unitAmount', v_unit::text)),
        'Upsell: ' || v_row.${s("title")}, v_on, true);
      v_amount := v_invoice.total;
      v_invoice_id := v_invoice.invoice_id;
    end if;
  end if;
  insert into ${changes} (${c("tenant")}, ${c("subscription")}, ${c("kind")}, ${c("effectiveOn")}, ${c("status")}, ${c("payload")}, ${c("amount")}, ${c("invoice")}, ${c("createdBy")}, ${c("appliedAt")})
  values (v_row.${s("tenant")}, v_row.${s("id")}, 'upsell', v_on, 'applied', v_line || jsonb_build_object('lineId', v_inserted.${l("id")}), v_amount, v_invoice_id, auth.uid(), now())
  returning * into v_new;
  ${k.log(
    "expanded",
    "v_row",
    `jsonb_build_object('changeId', v_new.${c("id")}, 'amount', v_amount::text)`,
    ctx.record({
      type: "subscription.expanded",
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'changeId', v_new.${c("id")}, 'kind', 'upsell', 'effectiveOn', v_on, 'amount', v_amount::text, 'currency', v_row.${s("currency")})`,
      subject: `'subscriptions/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "billing",
        targetType: "subscription",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `v_row.${s("title")}`,
        summary: "'upsold a subscription'",
      },
    }),
  )}
  return ${k.changeJson("v_new")};
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    ${k.invalid("SUBSCRIPTION_CHANGE_INVALID", "an upsell line needs a description, a quantity above zero and a price of zero or more")}
end;
$$;
${userGrant(`${fn("upsell_subscription")}(uuid, jsonb, date)`)}

-- Saves how the customer pays: payment: { customerRef, paymentMethodRef,
-- mandateRef, autopay }. Only the keys present change.
create or replace function ${fn("set_subscription_payment")}(subscription_id uuid, payment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_pay jsonb := coalesce(set_subscription_payment.payment, '{}'::jsonb);
  v_row ${subs}%rowtype;
begin${getSub("set_subscription_payment.subscription_id", manage, true)}
  update ${subs} x set
      ${s("customerRef")} = case when v_pay ? 'customerRef' then nullif(v_pay ->> 'customerRef', '') else x.${s("customerRef")} end,
      ${s("paymentMethodRef")} = case when v_pay ? 'paymentMethodRef' then nullif(v_pay ->> 'paymentMethodRef', '') else x.${s("paymentMethodRef")} end,
      ${s("mandateRef")} = case when v_pay ? 'mandateRef' then nullif(v_pay ->> 'mandateRef', '') else x.${s("mandateRef")} end,
      ${s("autopay")} = coalesce((v_pay ->> 'autopay')::boolean, x.${s("autopay")}),
      ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  if v_row.${s("autopay")} and v_row.${s("customerRef")} is null then
    ${k.invalid("SUBSCRIPTION_PAYMENT_INVALID", "automatic payment needs the payments provider's customer")}
  end if;
  return ${k.subJson("v_row")};
exception
  when invalid_text_representation or check_violation then
    ${k.invalid("SUBSCRIPTION_PAYMENT_INVALID", "payment references are short text and autopay is true or false")}
end;
$$;
${userGrant(`${fn("set_subscription_payment")}(uuid, jsonb)`)}

-- Clears the exception a failed charge set, so the billing run bills the
-- subscription again, and puts its failed charges back in the queue.
create or replace function ${fn("clear_subscription_exception")}(subscription_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${subs}%rowtype;
begin${getSub("clear_subscription_exception.subscription_id", collect, true)}
  if not v_row.${s("inException")} then
    ${k.statusInvalid("the subscription is not in exception")}
  end if;
  update ${periods} y set ${d("chargeStatus")} = 'pending', ${d("attempts")} = 0, ${d("nextAttemptAt")} = null, ${d("failureReason")} = null
    where y.${d("subscription")} = v_row.${s("id")} and y.${d("chargeStatus")} in ('failed', 'reversed');
  update ${subs} x set ${s("inException")} = false, ${s("exceptionReason")} = null, ${s("exceptionSince")} = null, ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;
  ${k.log("exception_cleared", "v_row", "'{}'::jsonb", k.subRecord("subscription.exception_cleared", "v_row", "cleared a subscription exception"))}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("clear_subscription_exception")}(uuid)`)}

create or replace function ${fn("get_subscription")}(subscription_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${subs}%rowtype;
begin${getSub("get_subscription.subscription_id", read)}
  return ${k.subJson("v_row")};
end;
$$;
${userGrant(`${fn("get_subscription")}(uuid)`)}

-- Subscriptions, newest first. filters is { status, planId, partyType,
-- partyId, inException (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_subscriptions")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_subscriptions.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(subList)}
begin
  if not ${can("list_subscriptions.tenant", read)} then
    ${k.forbidden("not allowed to read subscriptions")}
  end if;
  ${listBody(subList)}
end;
$$;
${userGrant(`${fn("list_subscriptions")}(${idType}, jsonb)`)}

${(
  [
    ["list_subscription_lines", lines, l, "startsOn", "lineJson"],
    ["list_subscription_periods", periods, d, "periodNo", "periodJson"],
    ["list_subscription_events", events, e, "occurredAt", "eventJson"],
    ["list_subscription_changes", changes, c, "createdAt", "changeJson"],
  ] as const
)
  .map(
    ([
      name,
      table,
      col,
      order,
      json,
    ]) => `create or replace function ${fn(name)}(subscription_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${subs}%rowtype;
begin${getSub(`${name}.subscription_id`, read)}
  return (
    select coalesce(jsonb_agg(${k[json]("y")} order by y.${col(order)}), '[]'::jsonb)
    from ${table} y where y.${col("subscription")} = v_row.${s("id")}
  );
end;
$$;
${userGrant(`${fn(name)}(uuid)`)}
`,
  )
  .join("\n")}
`;
}
