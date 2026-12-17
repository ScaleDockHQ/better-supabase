import type { CreditsEvents } from "../../blocks/credits/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { creditsCatalogFunctions, usageTrigger } from "./credits-catalog.ts";
import { creditsFunctions, GRANT_RESERVED } from "./credits-functions.ts";
import { CREDIT_MACHINES } from "./credits-machines.ts";
import { moduleOperations } from "./permissions-model.ts";

const GRANT = [
  "organizationId",
  "id",
  "kind",
  "amount",
  "remaining",
  "expiresAt",
  "status",
  "reason",
] as const;

const ACCOUNT = ["organizationId", "balance", "threshold"] as const;
const RATE = ["meter", "credits", "per", "unit"] as const;
const ALLOWANCE = ["organizationId", "plan", "amount", "period"] as const;

const EVENTS: BlockSqlEvents<CreditsEvents> = {
  "credit_grant.created": { subject: "credit-grants", payload: GRANT },
  "credit_grant.expired": { subject: "credit-grants", payload: GRANT },
  "credit_grant.revoked": { subject: "credit-grants", payload: GRANT },
  "credit_transaction.consumed": {
    subject: "credit-transactions",
    payload: [
      "organizationId",
      "id",
      "kind",
      "amount",
      "uncovered",
      "meter",
      "quantity",
      "balance",
    ],
  },
  "credit_account.updated": { subject: "credit-accounts", payload: ACCOUNT },
  "credit_account.low_balance_reached": {
    subject: "credit-accounts",
    payload: ACCOUNT,
  },
  "credit_rate.created": { subject: "credit-rates", payload: RATE },
  "credit_rate.updated": { subject: "credit-rates", payload: RATE },
  "credit_rate.deleted": { subject: "credit-rates", payload: RATE },
  "credit_allowance.created": {
    subject: "credit-allowances",
    payload: ALLOWANCE,
  },
  "credit_allowance.updated": {
    subject: "credit-allowances",
    payload: ALLOWANCE,
  },
  "credit_allowance.deleted": {
    subject: "credit-allowances",
    payload: ALLOWANCE,
  },
  "credit_grant.status_changed": statusEvent("credit-grants"),
};

const NAMES: BlockSqlNames = {
  entities: {
    credit_grant: { table: "grants", singular: "credit_grant", primary: true },
    credit_account: { table: "accounts", singular: "credit_account" },
    credit_transaction: {
      table: "transactions",
      singular: "credit_transaction",
    },
    credit_rate: { table: "rates", singular: "credit_rate" },
    credit_allowance: { table: "allowances", singular: "credit_allowance" },
  },
  events: EVENTS,
  hooks: [
    "before_credit_grant_create",
    "after_credit_grant_create",
    "before_credit_account_consume",
    "after_credit_account_consume",
  ],
  options: ["decimals", "enforce", "lowBalance"],
  tables: {
    accounts: {
      name: "credit_accounts",
      app: { writes: false },
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        tenant: "tenant_id",
        threshold: "low_threshold",
        notifiedAt: "low_notified_at",
        updatedAt: "updated_at",
      },
    },
    grants: {
      name: "credit_grants",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        kind: "kind",
        amount: "amount",
        remaining: "remaining",
        expiresAt: "expires_at",
        periodStart: "period_starts_at",
        status: "status",
        reason: "reason",
        referenceType: "reference_type",
        referenceId: "reference_id",
        requestKey: "request_key",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    transactions: {
      name: "credit_transactions",
      app: { writes: false },
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        kind: "kind",
        amount: "amount",
        uncovered: "uncovered",
        grant: "grant_id",
        meter: "meter",
        quantity: "quantity",
        slices: "slices",
        balanceAfter: "balance_after",
        reason: "reason",
        requestKey: "request_key",
        actor: "actor_id",
        createdAt: "created_at",
      },
    },
    rates: {
      name: "credit_rates",
      app: { writes: false },
      columns: {
        meter: "meter",
        credits: "credits",
        per: "per",
        unit: "unit",
        label: "label",
        updatedAt: "updated_at",
      },
    },
    allowances: {
      name: "credit_allowances",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        plan: "plan",
        amount: "amount",
        period: "period",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const accounts = ctx.table("accounts");
  const grants = ctx.table("grants");
  const transactions = ctx.table("transactions");
  const rates = ctx.table("rates");
  const allowances = ctx.table("allowances");
  const a = (column: string): string => ctx.col("accounts", column);
  const g = (column: string): string => ctx.col("grants", column);
  const t = (column: string): string => ctx.col("transactions", column);
  const r = (column: string): string => ctx.col("rates", column);
  const w = (column: string): string => ctx.col("allowances", column);
  const read = ctx.permission("read", moduleOperations("credits").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, using: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using }), { target: table })}`;

  return `
-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table if not exists ${accounts} (
  ${a("tenant")} ${ctx.idType} primary key,
  ${a("threshold")} numeric check (${a("threshold")} is null or ${a("threshold")} >= 0),
  ${a("notifiedAt")} timestamptz,
  ${a("updatedAt")} timestamptz not null default now()
);
${lockTable(accounts, { read: true })}
${readPolicy("accounts", accounts, ctx.scope.check(a("tenant"), read))}

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table if not exists ${grants} (
  ${g("id")} uuid primary key default gen_random_uuid(),
  ${g("tenant")} ${ctx.idType} not null,
  ${g("kind")} text not null check (${g("kind")} in ('allowance', 'top_up', 'adjustment')),
  ${g("amount")} numeric not null check (${g("amount")} > 0),
  ${g("remaining")} numeric not null check (${g("remaining")} >= 0),
  ${g("expiresAt")} timestamptz,
  ${g("periodStart")} timestamptz,
  ${g("status")} text not null default 'active' check (${statesCheck(ctx, CREDIT_MACHINES, "grants")}),
  ${g("reason")} text check (${g("reason")} is null or length(${g("reason")}) <= 2000),
  ${g("referenceType")} text check (${g("referenceType")} is null or length(${g("referenceType")}) <= 100),
  ${g("referenceId")} text check (${g("referenceId")} is null or length(${g("referenceId")}) <= 200),
  ${g("requestKey")} text check (${g("requestKey")} is null or length(${g("requestKey")}) <= 200),
  ${g("createdBy")} uuid,
  ${g("createdAt")} timestamptz not null default now(),
  check (${g("remaining")} <= ${g("amount")}),
  check ((${g("kind")} = 'allowance') = (${g("periodStart")} is not null)),
  check (${g("kind")} <> 'adjustment' or ${g("reason")} is not null)
);
create index if not exists ${index("grants", "spend_idx")} on ${grants} (${g("tenant")}, ${g("expiresAt")}) where ${g("status")} = 'active';
create index if not exists ${index("grants", "tenant_idx")} on ${grants} (${g("tenant")}, ${g("createdAt")} desc);
create index if not exists ${index("grants", "expiry_idx")} on ${grants} (${g("expiresAt")}) where ${g("status")} = 'active' and ${g("expiresAt")} is not null;
create unique index if not exists ${index("grants", "period_key")} on ${grants} (${g("tenant")}, ${g("periodStart")}) where ${g("kind")} = 'allowance';
create unique index if not exists ${index("grants", "request_key")} on ${grants} (${g("tenant")}, ${g("requestKey")}) where ${g("requestKey")} is not null;
${lockTable(grants, { read: true })}
${readPolicy("grants", grants, ctx.scope.check(g("tenant"), read))}

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table if not exists ${transactions} (
  ${t("id")} uuid primary key default gen_random_uuid(),
  ${t("tenant")} ${ctx.idType} not null,
  ${t("kind")} text not null check (${t("kind")} in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  ${t("amount")} numeric not null,
  ${t("uncovered")} numeric not null default 0 check (${t("uncovered")} >= 0),
  ${t("grant")} uuid references ${grants} (${g("id")}) on delete cascade,
  ${t("meter")} text,
  ${t("quantity")} numeric,
  ${t("slices")} jsonb not null default '[]'::jsonb,
  ${t("balanceAfter")} numeric not null default 0,
  ${t("reason")} text check (${t("reason")} is null or length(${t("reason")}) <= 2000),
  ${t("requestKey")} text check (${t("requestKey")} is null or length(${t("requestKey")}) <= 200),
  ${t("actor")} uuid,
  ${t("createdAt")} timestamptz not null default clock_timestamp()
);
create index if not exists ${index("transactions", "tenant_idx")} on ${transactions} (${t("tenant")}, ${t("createdAt")} desc);
create index if not exists ${index("transactions", "grant_idx")} on ${transactions} (${t("grant")}) where ${t("grant")} is not null;
create unique index if not exists ${index("transactions", "request_key")} on ${transactions} (${t("tenant")}, ${t("requestKey")}) where ${t("requestKey")} is not null;
${lockTable(transactions, { read: true })}
${readPolicy("transactions", transactions, ctx.scope.check(t("tenant"), read))}

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table if not exists ${rates} (
  ${r("meter")} text primary key check (${r("meter")} ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  ${r("credits")} numeric not null check (${r("credits")} >= 0),
  ${r("per")} numeric not null default 1 check (${r("per")} > 0),
  ${r("unit")} text check (${r("unit")} is null or length(${r("unit")}) <= 40),
  ${r("label")} text check (${r("label")} is null or length(${r("label")}) <= 200),
  ${r("updatedAt")} timestamptz not null default now()
);
${lockTable(rates, { read: true })}
${readPolicy("rates", rates, "true")}

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table if not exists ${allowances} (
  ${w("id")} uuid primary key default gen_random_uuid(),
  ${w("tenant")} ${ctx.idType},
  ${w("plan")} text not null check (length(${w("plan")}) between 1 and 100),
  ${w("amount")} numeric not null check (${w("amount")} > 0),
  ${w("period")} text not null default 'billing' check (${w("period")} in ('day', 'week', 'month', 'year', 'billing')),
  ${w("createdAt")} timestamptz not null default now(),
  ${w("updatedAt")} timestamptz not null default now(),
  unique nulls not distinct (${w("tenant")}, ${w("plan")})
);
create index if not exists ${index("allowances", "tenant_idx")} on ${allowances} (${w("tenant")});
${lockTable(allowances)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.
${tables(ctx)}${creditsFunctions(ctx)}${creditsCatalogFunctions(ctx)}${usageTrigger(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("grants", GRANT_RESERVED),
  ).contract;

  return [
    { name: "credit_balance", args: ["{id}"], returns: "jsonb" },
    { name: "estimate_credits", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "spend_credits",
      args: ["{id}", "jsonb", "text", "text", "jsonb", "uuid"],
      returns: "jsonb",
    },
    {
      name: "grant_credits",
      args: ["{id}", "jsonb", ...extra],
      returns: "jsonb",
    },
    {
      name: "adjust_credits",
      args: ["{id}", "numeric", "text", "text"],
      returns: "jsonb",
    },
    { name: "revoke_credit_grant", args: ["uuid", "text"], returns: "jsonb" },
    { name: "expire_credits", args: ["integer"], returns: "integer" },
    { name: "list_credit_grants", args: ["{id}", "boolean"], returns: "jsonb" },
    {
      name: "list_credit_transactions",
      args: ["{id}", "integer", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "set_credit_threshold",
      args: ["{id}", "numeric"],
      returns: "jsonb",
    },
    {
      name: "set_credit_rate",
      args: ["text", "numeric", "numeric", "text", "text"],
      returns: "jsonb",
    },
    { name: "delete_credit_rate", args: ["text"], returns: "boolean" },
    { name: "list_credit_rates", args: [], returns: "jsonb" },
    {
      name: "set_credit_allowance",
      args: ["{id}", "text", "numeric", "text"],
      returns: "jsonb",
    },
    {
      name: "delete_credit_allowance",
      args: ["{id}", "text"],
      returns: "boolean",
    },
    { name: "list_credit_allowances", args: ["{id}"], returns: "jsonb" },
  ];
}

export const CREDITS: BlockSqlDefinition = {
  name: "credits",
  scopes: ["tenant"],
  title: "Credits",
  description:
    "A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.",
  requires: ["memberships", "permissions", "usage"],
  integrates: ["outbox", "audit", "notifications", "entitlements", "ledger"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  machines: CREDIT_MACHINES,
  build,
};
