import type { StoredValueEvents } from "../../blocks/stored-value/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  accountingContributions,
  accountingSourcesSql,
} from "../accounting-sources-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";
import { storedValueAccountingSources } from "./stored-value-accounting.ts";
import {
  storedValueExtensionsContract,
  storedValueExtensionsSql,
} from "./stored-value-extensions.ts";
import {
  storedValueFunctions,
  WALLET_RESERVED,
} from "./stored-value-functions.ts";

const WALLET = [
  "organizationId",
  "id",
  "partyType",
  "partyId",
  "kind",
  "unit",
  "status",
] as const;

const MOVEMENT = [
  "organizationId",
  "id",
  "walletId",
  "lotId",
  "kind",
  "quantity",
  "unit",
  "balance",
  "revenueAmount",
  "refundAmount",
  "currency",
  "referenceType",
  "referenceId",
] as const;

const EVENTS: BlockSqlEvents<StoredValueEvents> = {
  "value_wallet.opened": { subject: "value-wallets", payload: WALLET },
  "value_wallet.closed": { subject: "value-wallets", payload: WALLET },
  "value_movement.issued": { subject: "value-wallets", payload: MOVEMENT },
  "value_movement.consumed": { subject: "value-wallets", payload: MOVEMENT },
  "value_movement.expired": { subject: "value-wallets", payload: MOVEMENT },
  "value_movement.refunded": { subject: "value-wallets", payload: MOVEMENT },
  "value_movement.restored": { subject: "value-wallets", payload: MOVEMENT },
};

const NAMES: BlockSqlNames = {
  entities: {
    value_wallet: {
      table: "wallets",
      singular: "value_wallet",
      primary: true,
      subject: {
        title: "name",
        permissions: { read: "read", write: "manage" },
        search: { title: "name", body: [] },
      },
    },
    value_lot: { table: "lots", singular: "value_lot" },
    value_movement: { table: "movements", singular: "value_movement" },
  },
  events: EVENTS,
  hooks: [
    "before_stored_value_issue",
    "after_stored_value_issue",
    "before_stored_value_consume",
    "after_stored_value_consume",
    "after_stored_value_expire",
  ],
  options: ["giftCardValidDays", "products"],
  tables: {
    wallets: {
      name: "value_wallets",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        partyType: "party_type",
        partyId: "party_id",
        kind: "kind",
        unit: "unit",
        name: "name",
        status: "status",
        codeHash: "code_hash",
        codeHint: "code_hint",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    lots: {
      name: "value_lots",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        wallet: "wallet_id",
        quantity: "quantity",
        remaining: "remaining",
        paid: "paid",
        fundingCurrency: "funding_currency",
        released: "released",
        refunded: "refunded",
        expiresAt: "expires_at",
        status: "status",
        source: "source",
        referenceType: "reference_type",
        referenceId: "reference_id",
        note: "note",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    products: {
      name: "stored_value_products",
      keepsName: true,
      tenantOf: "wallets",
      app: {},
      optionalTable: true,
      omitUnless: { option: "products", value: true },
      lifecycle: { tenant: "tenant", export: true },
      columns: { tenant: "tenant_id" },
    },
    movements: {
      name: "value_movements",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        wallet: "wallet_id",
        lot: "lot_id",
        kind: "kind",
        quantity: "quantity",
        revenueAmount: "revenue_amount",
        refundAmount: "refund_amount",
        currency: "currency",
        balanceAfter: "balance_after",
        referenceType: "reference_type",
        referenceId: "reference_id",
        restores: "restores_id",
        requestKey: "request_key",
        slice: "slice",
        note: "note",
        ledgerTransaction: "ledger_transaction_id",
        actor: "actor_id",
        createdAt: "created_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const wallets = ctx.table("wallets");
  const lots = ctx.table("lots");
  const movements = ctx.table("movements");
  const w = (column: string): string => ctx.col("wallets", column);
  const l = (column: string): string => ctx.col("lots", column);
  const m = (column: string): string => ctx.col("movements", column);
  const read = ctx.permission("read", moduleOperations("stored-value").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table if not exists ${wallets} (
  ${w("id")} uuid primary key default gen_random_uuid(),
  ${w("tenant")} ${ctx.idType} not null,
  ${w("partyType")} text,
  ${w("partyId")} text,
  ${w("kind")} text not null check (${w("kind")} in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  ${w("unit")} text not null check (${w("unit")} ~ '^[A-Z]{3}$' or ${w("unit")} ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  ${w("name")} text not null check (length(${w("name")}) between 1 and 200),
  ${w("status")} text not null default 'active' check (${w("status")} in ('active', 'closed')),
  ${w("codeHash")} text,
  ${w("codeHint")} text,
  ${w("metadata")} jsonb not null default '{}'::jsonb,
  ${w("createdBy")} uuid,
  ${w("createdAt")} timestamptz not null default now(),
  ${w("updatedAt")} timestamptz not null default now(),
  unique (${w("tenant")}, ${w("id")}),
  check ((${w("partyType")} is null) = (${w("partyId")} is null)),
  check (${w("kind")} = 'gift_card' or ${w("partyType")} is not null),
  check ((${w("kind")} = 'gift_card') = (${w("codeHash")} is not null)),
  check (${w("kind")} = 'pack' or ${w("unit")} ~ '^[A-Z]{3}$')
);
create unique index if not exists ${index("wallets", "party_key")} on ${wallets} (${w("tenant")}, ${w("kind")}, ${w("unit")}, ${w("partyType")}, ${w("partyId")}) where ${w("kind")} <> 'gift_card';
create unique index if not exists ${index("wallets", "code_key")} on ${wallets} (${w("tenant")}, ${w("codeHash")}) where ${w("codeHash")} is not null;
create index if not exists ${index("wallets", "party_idx")} on ${wallets} (${w("tenant")}, ${w("partyType")}, ${w("partyId")});
${lockTable(wallets, { read: true })}
${readPolicy("wallets", wallets, w("tenant"))}

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table if not exists ${lots} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("wallet")} uuid not null,
  ${l("quantity")} bigint not null check (${l("quantity")} > 0),
  ${l("remaining")} bigint not null check (${l("remaining")} >= 0),
  ${l("paid")} bigint not null default 0 check (${l("paid")} >= 0),
  ${l("fundingCurrency")} char(3) check (${l("fundingCurrency")} is null or ${l("fundingCurrency")} ~ '^[A-Z]{3}$'),
  ${l("released")} bigint not null default 0 check (${l("released")} >= 0),
  ${l("refunded")} bigint not null default 0 check (${l("refunded")} >= 0),
  ${l("expiresAt")} timestamptz,
  ${l("status")} text not null default 'active' check (${l("status")} in ('active', 'exhausted', 'expired')),
  ${l("source")} text not null default 'grant' check (${l("source")} in ('purchase', 'grant', 'adjustment', 'migration')),
  ${l("referenceType")} text check (${l("referenceType")} is null or length(${l("referenceType")}) <= 100),
  ${l("referenceId")} text check (${l("referenceId")} is null or length(${l("referenceId")}) <= 200),
  ${l("note")} text check (${l("note")} is null or length(${l("note")}) <= 2000),
  ${l("createdBy")} uuid,
  ${l("createdAt")} timestamptz not null default now(),
  foreign key (${l("tenant")}, ${l("wallet")}) references ${wallets} (${w("tenant")}, ${w("id")}) on delete cascade,
  unique (${l("tenant")}, ${l("id")}),
  check (${l("remaining")} <= ${l("quantity")}),
  check (${l("paid")} = 0 or ${l("fundingCurrency")} is not null),
  check (${l("released")} + ${l("refunded")} <= ${l("paid")})
);
create index if not exists ${index("lots", "spend_idx")} on ${lots} (${l("wallet")}, ${l("expiresAt")}) where ${l("status")} = 'active' and ${l("remaining")} > 0;
create index if not exists ${index("lots", "wallet_idx")} on ${lots} (${l("tenant")}, ${l("wallet")});
create index if not exists ${index("lots", "expiry_idx")} on ${lots} (${l("tenant")}, ${l("expiresAt")}) where ${l("status")} = 'active' and ${l("remaining")} > 0 and ${l("expiresAt")} is not null;
${lockTable(lots, { read: true })}
${readPolicy("lots", lots, l("tenant"))}

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table if not exists ${movements} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${ctx.idType} not null,
  ${m("wallet")} uuid not null,
  ${m("lot")} uuid,
  ${m("kind")} text not null check (${m("kind")} in ('issue', 'consume', 'expire', 'refund', 'restore')),
  ${m("quantity")} bigint not null check (${m("quantity")} > 0),
  ${m("revenueAmount")} bigint not null default 0,
  ${m("refundAmount")} bigint not null default 0 check (${m("refundAmount")} >= 0),
  ${m("currency")} char(3),
  ${m("balanceAfter")} bigint not null default 0,
  ${m("referenceType")} text check (${m("referenceType")} is null or length(${m("referenceType")}) <= 100),
  ${m("referenceId")} text check (${m("referenceId")} is null or length(${m("referenceId")}) <= 200),
  ${m("restores")} uuid,
  ${m("requestKey")} text check (${m("requestKey")} is null or length(${m("requestKey")}) <= 200),
  ${m("slice")} integer not null default 0,
  ${m("note")} text check (${m("note")} is null or length(${m("note")}) <= 2000),
  ${m("ledgerTransaction")} uuid,
  ${m("actor")} uuid,
  ${m("createdAt")} timestamptz not null default clock_timestamp(),
  foreign key (${m("tenant")}, ${m("wallet")}) references ${wallets} (${w("tenant")}, ${w("id")}) on delete cascade,
  foreign key (${m("tenant")}, ${m("lot")}) references ${lots} (${l("tenant")}, ${l("id")}) on delete cascade,
  foreign key (${m("restores")}) references ${movements} (${m("id")}) on delete restrict
);
create unique index if not exists ${index("movements", "request_key")} on ${movements} (${m("tenant")}, ${m("kind")}, ${m("requestKey")}, ${m("slice")}) where ${m("requestKey")} is not null;
create unique index if not exists ${index("movements", "restore_key")} on ${movements} (${m("restores")}) where ${m("restores")} is not null;
create index if not exists ${index("movements", "wallet_idx")} on ${movements} (${m("tenant")}, ${m("wallet")}, ${m("createdAt")} desc);
create index if not exists ${index("movements", "lot_idx")} on ${movements} (${m("tenant")}, ${m("lot")}) where ${m("lot")} is not null;
${lockTable(movements, { read: true })}
${readPolicy("movements", movements, m("tenant"))}
`;
}

/** Moves the wallets of a merged party to the record it merged into. */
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
        table: ctx.table("wallets"),
        type: ctx.col("wallets", "partyType"),
        id: ctx.col("wallets", "partyId"),
      },
      "v_type",
    ),
  );
}

const CONTRIBUTES: BlockContributes = {
  accounting: (own) =>
    accountingContributions(own, storedValueAccountingSources(own)),
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.
${tables(ctx)}${storedValueFunctions(ctx)}${partyMerges(ctx)}${accountingSourcesSql(ctx, storedValueAccountingSources(ctx))}${storedValueExtensionsSql(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("wallets", WALLET_RESERVED),
  ).contract;

  return [
    {
      name: "issue_stored_value",
      args: ["{id}", "jsonb", ...extra],
      returns: "jsonb",
    },
    { name: "consume_stored_value", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "refund_stored_value", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "restore_stored_value", args: ["uuid", "text"], returns: "jsonb" },
    {
      name: "expire_stored_value",
      args: ["{id}", "timestamptz"],
      returns: "jsonb",
    },
    { name: "close_value_wallet", args: ["uuid", "text"], returns: "jsonb" },
    { name: "get_value_wallet", args: ["uuid"], returns: "jsonb" },
    { name: "find_gift_card", args: ["{id}", "text"], returns: "jsonb" },
    { name: "list_value_wallets", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "list_value_lots", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_value_movements",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    {
      name: "value_balances",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    { name: "stored_value_liability", args: ["{id}"], returns: "jsonb" },
    ...storedValueExtensionsContract(ctx),
  ];
}

export const STORED_VALUE: BlockSqlDefinition = {
  name: "stored-value",
  scopes: ["tenant"],
  title: "Stored value",
  description:
    "Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.",
  requires: ["memberships", "permissions", "subjects", "ledger"],
  integrates: ["outbox", "audit", "accounting"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contributes: CONTRIBUTES,
  contract,
  build,
};
