import type { FinancingEvents } from "../../blocks/financing/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import {
  FINANCING_RESERVED,
  financingFunctions,
} from "./financing-functions.ts";
import { moduleOperations } from "./permissions-model.ts";

const AGREEMENT_PAYLOAD = [
  "organizationId",
  "id",
  "kind",
  "assetId",
  "partyType",
  "partyId",
  "status",
  "principal",
  "payment",
  "currency",
] as const;

const EVENTS: BlockSqlEvents<FinancingEvents> = {
  "financing_agreement.created": {
    subject: "financing-agreements",
    payload: AGREEMENT_PAYLOAD,
  },
  "financing_agreement.activated": {
    subject: "financing-agreements",
    payload: AGREEMENT_PAYLOAD,
  },
  "financing_agreement.settled": {
    subject: "financing-agreements",
    payload: AGREEMENT_PAYLOAD,
  },
  "financing_agreement.completed": {
    subject: "financing-agreements",
    payload: AGREEMENT_PAYLOAD,
  },
  "financing_agreement.terminated": {
    subject: "financing-agreements",
    payload: AGREEMENT_PAYLOAD,
  },
  "financing_agreement.charged": {
    subject: "financing-agreements",
    payload: [
      "organizationId",
      "id",
      "installmentId",
      "sequence",
      "dueOn",
      "amount",
      "currency",
      "transactionId",
    ],
  },
  "financing_agreement.paid": {
    subject: "financing-agreements",
    payload: ["organizationId", "id", "transactionId", "amount", "currency"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    financing_agreement: {
      table: "agreements",
      singular: "financing_agreement",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "manage" },
        search: { title: "title", body: [] },
      },
    },
  },
  events: EVENTS,
  tables: {
    agreements: {
      name: "financing_agreements",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        partyType: "party_type",
        partyId: "party_id",
        title: "title",
        kind: "kind",
        status: "status",
        currency: "currency",
        price: "price",
        downPayment: "down_payment",
        fees: "fees",
        principal: "principal",
        annualRateBps: "annual_rate_bps",
        termMonths: "term_months",
        balloon: "balloon",
        payment: "payment",
        startsOn: "starts_on",
        firstDueOn: "first_due_on",
        usageAllowance: "usage_allowance",
        usageUnit: "usage_unit",
        excessPrice: "excess_price",
        startMeter: "start_meter",
        endMeter: "end_meter",
        activatedAt: "activated_at",
        endedOn: "ended_on",
        endReason: "end_reason",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    installments: {
      name: "financing_installments",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        agreement: "agreement_id",
        sequence: "sequence",
        kind: "kind",
        dueOn: "due_on",
        amount: "amount",
        principal: "principal",
        interest: "interest",
        balanceAfter: "balance_after",
        status: "status",
        transaction: "transaction_id",
        postedAt: "posted_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const assets = ctx.of("assets");
  const agreements = ctx.table("agreements");
  const installments = ctx.table("installments");
  const g = (column: string): string => ctx.col("agreements", column);
  const i = (column: string): string => ctx.col("installments", column);
  const ops = moduleOperations("financing");
  const read = ctx.permission("read", ops.read);
  const asset = `${assets.table("assets")} (${assets.col("assets", "id")})`;

  const money = (column: string): string =>
    `${column} bigint not null default 0 check (${column} >= 0)`;

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A loan, hire purchase or lease of an asset (or of nothing, for a plain
-- loan) to a party, repaid in monthly installments with an optional balloon
-- or residual value. Money is minor units (ADR 0037).
create table if not exists ${agreements} (
  ${g("id")} uuid primary key default gen_random_uuid(),
  ${g("tenant")} ${ctx.idType} not null,
  ${g("asset")} uuid references ${asset} on delete restrict,
  -- The borrower or lessee: a registered subject such as a contact.
  ${g("partyType")} text not null,
  ${g("partyId")} text not null,
  ${g("title")} text not null check (length(${g("title")}) between 1 and 200),
  ${g("kind")} text not null check (${g("kind")} in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease')),
  ${g("status")} text not null default 'draft' check (${g("status")} in ('draft', 'active', 'completed', 'settled', 'terminated')),
  ${g("currency")} char(3) not null check (${g("currency")} ~ '^[A-Z]{3}$'),
  -- The cash price of the asset, or the loan amount.
  ${g("price")} bigint not null check (${g("price")} > 0),
  ${money(g("downPayment"))},
  -- Fees added to the amount financed, such as an arrangement fee.
  ${money(g("fees"))},
  -- price - down_payment + fees: the amount financed.
  ${g("principal")} bigint not null check (${g("principal")} > 0),
  -- The nominal yearly interest rate in basis points: 599 is 5.99%.
  ${g("annualRateBps")} integer not null check (${g("annualRateBps")} between 0 and 100000),
  ${g("termMonths")} integer not null check (${g("termMonths")} between 1 and 600),
  -- A loan's or hire purchase's last, larger payment, or a lease's residual
  -- value: what the lessee pays to keep the asset at the end.
  ${money(g("balloon"))},
  -- Each monthly installment.
  ${g("payment")} bigint not null check (${g("payment")} >= 0),
  ${g("startsOn")} date not null,
  ${g("firstDueOn")} date not null,
  -- An operating lease's yearly usage allowance, such as 15 000 km, and the
  -- price per usage unit past it, charged at the end.
  ${g("usageAllowance")} numeric check (${g("usageAllowance")} is null or ${g("usageAllowance")} >= 0),
  ${g("usageUnit")} text check (${g("usageUnit")} is null or length(${g("usageUnit")}) between 1 and 40),
  ${money(g("excessPrice"))},
  ${g("startMeter")} numeric,
  ${g("endMeter")} numeric,
  ${g("activatedAt")} timestamptz,
  ${g("endedOn")} date,
  ${g("endReason")} text check (${g("endReason")} is null or length(${g("endReason")}) <= 2000),
  ${g("metadata")} jsonb not null default '{}'::jsonb,
  ${g("createdBy")} uuid,
  ${g("createdAt")} timestamptz not null default now(),
  ${g("updatedAt")} timestamptz not null default now(),
  check (${g("downPayment")} < ${g("price")}),
  check (${g("balloon")} < ${g("principal")}),
  check (${g("firstDueOn")} >= ${g("startsOn")})
);
create index if not exists ${index("agreements", "tenant_idx")} on ${agreements} (${g("tenant")}, ${g("status")}, ${g("startsOn")} desc);
create index if not exists ${index("agreements", "asset_idx")} on ${agreements} (${g("asset")}) where ${g("asset")} is not null;
create index if not exists ${index("agreements", "party_idx")} on ${agreements} (${g("tenant")}, ${g("partyType")}, ${g("partyId")});
${lockTable(agreements, { read: true })}
${readPolicy("agreements", agreements, g("tenant"))}

-- The repayment schedule: one row per monthly installment with its principal
-- and interest, and a loan's balloon. Each posts on the ledger once, when due.
create table if not exists ${installments} (
  ${i("id")} uuid primary key default gen_random_uuid(),
  ${i("tenant")} ${ctx.idType} not null,
  ${i("agreement")} uuid not null references ${agreements} (${g("id")}) on delete cascade,
  ${i("sequence")} integer not null check (${i("sequence")} >= 1),
  ${i("kind")} text not null default 'regular' check (${i("kind")} in ('regular', 'balloon')),
  ${i("dueOn")} date not null,
  ${i("amount")} bigint not null check (${i("amount")} >= 0),
  ${i("principal")} bigint not null,
  ${i("interest")} bigint not null check (${i("interest")} >= 0),
  ${i("balanceAfter")} bigint not null check (${i("balanceAfter")} >= 0),
  ${i("status")} text not null default 'scheduled' check (${i("status")} in ('scheduled', 'posted', 'cancelled')),
  ${i("transaction")} uuid,
  ${i("postedAt")} timestamptz,
  unique (${i("agreement")}, ${i("sequence")}),
  check (${i("amount")} = ${i("principal")} + ${i("interest")})
);
create index if not exists ${index("installments", "due_idx")} on ${installments} (${i("tenant")}, ${i("status")}, ${i("dueOn")});
create index if not exists ${index("installments", "transaction_idx")} on ${installments} (${i("transaction")}) where ${i("transaction")} is not null;
${lockTable(installments, { read: true })}
${readPolicy("installments", installments, i("tenant"))}
`;
}

/** Moves the agreements of a merged party to the record it merged into. */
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
        table: ctx.table("agreements"),
        type: ctx.col("agreements", "partyType"),
        id: ctx.col("agreements", "partyId"),
      },
      "v_type",
    ),
  );
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  for (const needed of ["assets", "ledger"]) {
    if (ctx.of(needed).mode === "custom") {
      throw new TypeError(
        `blocks.financing needs the ${needed} tables; ${needed} can't be in custom mode`,
      );
    }
  }

  return `${schemaPreamble(ctx)}
-- Financing: loans, hire purchase, and finance and operating leases repaid in
-- monthly annuity installments with a balloon or residual value. The schedule
-- splits each installment into principal and interest; installments post on
-- the ledger when due, and an early payoff, a purchase at the residual or a
-- return with excess usage closes the agreement.
${tables(ctx)}${financingFunctions(ctx)}${partyMerges(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("agreements", FINANCING_RESERVED),
  ).contract;

  return [
    { name: "quote_financing", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "create_financing_agreement",
      args: ["{id}", "text", "text", "jsonb", ...extra],
      returns: "jsonb",
    },
    {
      name: "activate_financing_agreement",
      args: ["uuid", "numeric"],
      returns: "jsonb",
    },
    {
      name: "post_due_installments",
      args: ["{id}", "date", "integer"],
      returns: "integer",
    },
    {
      name: "record_financing_payment",
      args: ["uuid", "bigint", "timestamptz", "text"],
      returns: "jsonb",
    },
    {
      name: "quote_financing_payoff",
      args: ["uuid", "date", "bigint"],
      returns: "jsonb",
    },
    {
      name: "settle_financing_agreement",
      args: ["uuid", "date", "bigint"],
      returns: "jsonb",
    },
    {
      name: "complete_financing_agreement",
      args: ["uuid", "numeric", "boolean"],
      returns: "jsonb",
    },
    {
      name: "terminate_financing_agreement",
      args: ["uuid", "text"],
      returns: "jsonb",
    },
    { name: "get_financing_agreement", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_financing_agreements",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "list_financing_installments", args: ["uuid"], returns: "jsonb" },
  ];
}

export const FINANCING: BlockSqlDefinition = {
  name: "financing",
  scopes: ["tenant"],
  title: "Financing",
  description:
    "Loans, hire purchase, and finance and operating leases of assets to parties: monthly annuity schedules with down payment, financed fees, APR, balloon or residual value, installments posted on the ledger when due and split into principal and interest, payoff quotes and early settlement, purchase or return at the end with excess usage charged, and termination that calls in the outstanding principal.",
  requires: ["memberships", "permissions", "subjects", "assets", "ledger"],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
