import type { RentalsEvents } from "../../blocks/rentals/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { ensureExclusion } from "../exclusion.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";
import { rentalsBilling } from "./rentals-billing.ts";
import {
  RENTALS_EXTENSIONS_CONTRACT,
  rentalsExtensionsSql,
} from "./rentals-extensions.ts";
import { RENTAL_RESERVED, rentalsFunctions } from "./rentals-functions.ts";
import { BILLING_INTERVALS } from "./rentals-units.ts";

const RENTAL_PAYLOAD = [
  "organizationId",
  "id",
  "assetId",
  "kind",
  "partyType",
  "partyId",
  "status",
  "startsAt",
  "endsAt",
  "currency",
] as const;

const LINE_PAYLOAD = [
  "organizationId",
  "id",
  "rentalId",
  "lineId",
  "kind",
  "amount",
  "currency",
] as const;

const INVOICED_PAYLOAD = [
  "organizationId",
  "id",
  "invoiceId",
  "periodStart",
  "periodEnd",
  "billedThrough",
  "amount",
  "currency",
] as const;

const RATE_PAYLOAD = [
  "organizationId",
  "id",
  "assetId",
  "assetKind",
  "unit",
  "price",
  "currency",
  "active",
] as const;

const EVENTS: BlockSqlEvents<RentalsEvents> = {
  "rental.created": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.confirmed": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.extended": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.started": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.returned": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.closed": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.cancelled": { subject: "rentals", payload: RENTAL_PAYLOAD },
  "rental.line_added": { subject: "rentals", payload: LINE_PAYLOAD },
  "rental.invoiced": { subject: "rentals", payload: INVOICED_PAYLOAD },
  "rental.paid": {
    subject: "rentals",
    payload: ["organizationId", "id", "transactionId", "amount", "currency"],
  },
  "rental.pickup_reminded": {
    subject: "rentals",
    payload: ["organizationId", "id"],
  },
  "rental.return_reminded": {
    subject: "rentals",
    payload: ["organizationId", "id"],
  },
  "rental.became_overdue": {
    subject: "rentals",
    payload: ["organizationId", "id"],
  },
  "rental_rate.created": { subject: "rental-rates", payload: RATE_PAYLOAD },
  "rental_rate.updated": { subject: "rental-rates", payload: RATE_PAYLOAD },
};

const NAMES: BlockSqlNames = {
  entities: {
    rental: {
      table: "rentals",
      singular: "rental",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "manage" },
        search: { title: "title", body: [] },
      },
    },
    rental_rate: { table: "rates", singular: "rental_rate" },
  },
  events: EVENTS,
  hooks: [
    "before_rental_bill",
    "after_rental_bill",
    "before_rental_check_out",
    "after_rental_check_out",
    "before_rental_check_in",
    "after_rental_check_in",
  ],
  options: ["noOverlap", "timeZone", "assetKind", "pricing", "dueEvents"],
  tables: {
    rates: {
      name: "rental_rates",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        assetKind: "asset_kind",
        name: "name",
        unit: "unit",
        price: "price",
        currency: "currency",
        minUnits: "min_units",
        seasonFrom: "season_from",
        seasonTo: "season_to",
        includedUsage: "included_usage",
        usageUnit: "usage_unit",
        overagePrice: "overage_price",
        latePrice: "late_price",
        graceMinutes: "grace_minutes",
        fuelPrice: "fuel_price",
        deposit: "deposit",
        turnoverMinutes: "turnover_minutes",
        billingInterval: "billing_interval",
        active: "active",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    rentals: {
      name: "rentals",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        kind: "kind",
        partyType: "party_type",
        partyId: "party_id",
        title: "title",
        status: "status",
        startsAt: "starts_at",
        endsAt: "ends_at",
        turnoverMinutes: "turnover_minutes",
        blockedUntil: "blocked_until",
        rate: "rate_id",
        unit: "unit",
        units: "units",
        unitPrice: "unit_price",
        currency: "currency",
        includedUsage: "included_usage",
        usageUnit: "usage_unit",
        overagePrice: "overage_price",
        latePrice: "late_price",
        graceMinutes: "grace_minutes",
        fuelPrice: "fuel_price",
        deposit: "deposit",
        billingInterval: "billing_interval",
        billingAnchor: "billing_anchor",
        billedThrough: "billed_until",
        checkedOutAt: "checked_out_at",
        outMeter: "out_meter",
        outFuel: "out_fuel",
        outNotes: "out_notes",
        returnedAt: "returned_at",
        inMeter: "in_meter",
        inFuel: "in_fuel",
        inNotes: "in_notes",
        closedAt: "closed_at",
        cancelledAt: "cancelled_at",
        cancelReason: "cancel_reason",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    lines: {
      name: "rental_lines",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        rental: "rental_id",
        kind: "kind",
        description: "description",
        quantity: "quantity",
        unitPrice: "unit_price",
        amount: "amount",
        currency: "currency",
        transaction: "transaction_id",
        invoice: "invoice_id",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    periods: {
      name: "rental_periods",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        rental: "rental_id",
        periodStart: "starts_at",
        periodEnd: "ends_at",
        days: "days",
        nominalDays: "nominal_days",
        amount: "amount",
        currency: "currency",
        invoice: "invoice_id",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    extras: {
      name: "rental_extras",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        variant: "variant_id",
        rule: "rule",
        unitPrice: "unit_price",
        currency: "currency",
        active: "active",
        createdAt: "created_at",
      },
    },
    handovers: {
      name: "rental_handovers",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        rental: "rental_id",
        direction: "direction",
        meter: "meter",
        fuel: "fuel",
        notes: "notes",
        recordedAt: "recorded_at",
      },
    },
  },
};

/** The statuses whose rentals hold their asset. */
const HOLDING = "('reserved', 'checked_out')";

/** The exclusion that keeps an asset's held rentals from overlapping. */
function rentalOverlap(ctx: BlockSqlContext): string {
  if (!ctx.flag("noOverlap", false) || !ctx.owns("rentals")) {
    return "";
  }

  const r = (column: string): string => ctx.col("rentals", column);

  return `\n${ensureExclusion(
    ctx.table("rentals"),
    ctx.naming.rename("rentals_no_overlap_excl"),
    [
      { expression: r("asset"), operator: "=" },
      {
        expression: `tstzrange(${r("startsAt")}, ${r("blockedUntil")}, '[)')`,
        operator: "&&",
      },
    ],
    `${r("status")} in ${HOLDING}`,
  )}`;
}

function tables(ctx: BlockSqlContext): string {
  const assets = ctx.of("assets");
  const rates = ctx.table("rates");
  const rentals = ctx.table("rentals");
  const lines = ctx.table("lines");
  const t = (column: string): string => ctx.col("rates", column);
  const r = (column: string): string => ctx.col("rentals", column);
  const n = (column: string): string => ctx.col("lines", column);
  const periods = ctx.table("periods");
  const d = (column: string): string => ctx.col("periods", column);
  const ops = moduleOperations("rentals");
  const read = ctx.permission("read", ops.read);
  const asset = `${assets.table("assets")} (${assets.col("assets", "id")})`;

  const money = (column: string): string =>
    `${column} bigint not null default 0 check (${column} >= 0)`;

  const billing = (column: string): string =>
    `${column} text not null default 'on_close' check (${column} in (${BILLING_INTERVALS.map((value) => `'${value}'`).join(", ")}))`;

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table if not exists ${rates} (
  ${t("id")} uuid primary key default gen_random_uuid(),
  ${t("tenant")} ${ctx.idType} not null,
  ${t("asset")} uuid references ${asset} on delete cascade,
  ${t("assetKind")} text check (${t("assetKind")} is null or length(${t("assetKind")}) between 1 and 100),
  ${t("name")} text not null check (length(${t("name")}) between 1 and 200),
  ${t("unit")} text not null check (${t("unit")} in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  ${t("price")} bigint not null check (${t("price")} >= 0),
  ${t("currency")} char(3) not null check (${t("currency")} ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  ${t("minUnits")} integer not null default 1 check (${t("minUnits")} >= 1),
  -- A season: the rate applies to rentals that start in it.
  ${t("seasonFrom")} date,
  ${t("seasonTo")} date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  ${t("includedUsage")} numeric check (${t("includedUsage")} is null or ${t("includedUsage")} >= 0),
  ${t("usageUnit")} text check (${t("usageUnit")} is null or ${t("usageUnit")} ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  ${money(t("overagePrice"))},
  -- Per started hour returned late, after grace_minutes.
  ${money(t("latePrice"))},
  ${t("graceMinutes")} integer not null default 0 check (${t("graceMinutes")} >= 0),
  -- Per percentage point of fuel or charge missing on return.
  ${money(t("fuelPrice"))},
  ${money(t("deposit"))},
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  ${t("turnoverMinutes")} integer not null default 0 check (${t("turnoverMinutes")} >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  ${billing(t("billingInterval"))},
  ${t("active")} boolean not null default true,
  ${t("createdAt")} timestamptz not null default now(),
  ${t("updatedAt")} timestamptz not null default now(),
  check (${t("seasonTo")} is null or ${t("seasonFrom")} is null or ${t("seasonTo")} >= ${t("seasonFrom")})
);
create index if not exists ${index("rates", "tenant_idx")} on ${rates} (${t("tenant")}, ${t("assetKind")});
create index if not exists ${index("rates", "asset_idx")} on ${rates} (${t("asset")}) where ${t("asset")} is not null;
${lockTable(rates, { read: true })}
${readPolicy("rates", rates, t("tenant"))}

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table if not exists ${rentals} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("asset")} uuid not null references ${asset} on delete restrict,
  ${r("kind")} text not null default 'rental' check (${r("kind")} in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  ${r("partyType")} text,
  ${r("partyId")} text,
  ${r("title")} text not null check (length(${r("title")}) between 1 and 200),
  ${r("status")} text not null default 'reserved' check (${r("status")} in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  ${r("startsAt")} timestamptz not null,
  ${r("endsAt")} timestamptz not null,
  ${r("turnoverMinutes")} integer not null default 0 check (${r("turnoverMinutes")} >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  ${r("blockedUntil")} timestamptz not null,
  ${r("rate")} uuid references ${rates} (${t("id")}) on delete set null,
  ${r("unit")} text check (${r("unit")} is null or ${r("unit")} in ('hour', 'day', 'night', 'week', 'month')),
  ${r("units")} integer check (${r("units")} is null or ${r("units")} >= 1),
  ${r("unitPrice")} bigint check (${r("unitPrice")} is null or ${r("unitPrice")} >= 0),
  ${r("currency")} char(3) check (${r("currency")} is null or ${r("currency")} ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  ${r("includedUsage")} numeric,
  ${r("usageUnit")} text,
  ${money(r("overagePrice"))},
  ${money(r("latePrice"))},
  ${r("graceMinutes")} integer not null default 0 check (${r("graceMinutes")} >= 0),
  ${money(r("fuelPrice"))},
  ${money(r("deposit"))},
  ${billing(r("billingInterval"))},
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  ${r("billingAnchor")} date,
  -- The end of the last period billed: the next run starts there.
  ${r("billedThrough")} timestamptz,
  ${r("checkedOutAt")} timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  ${r("outMeter")} numeric,
  ${r("outFuel")} smallint check (${r("outFuel")} is null or ${r("outFuel")} between 0 and 100),
  ${r("outNotes")} text check (${r("outNotes")} is null or length(${r("outNotes")}) <= 4000),
  ${r("returnedAt")} timestamptz,
  ${r("inMeter")} numeric,
  ${r("inFuel")} smallint check (${r("inFuel")} is null or ${r("inFuel")} between 0 and 100),
  ${r("inNotes")} text check (${r("inNotes")} is null or length(${r("inNotes")}) <= 4000),
  ${r("closedAt")} timestamptz,
  ${r("cancelledAt")} timestamptz,
  ${r("cancelReason")} text check (${r("cancelReason")} is null or length(${r("cancelReason")}) <= 2000),
  ${r("metadata")} jsonb not null default '{}'::jsonb,
  ${r("createdBy")} uuid,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  check (${r("endsAt")} > ${r("startsAt")}),
  check (${r("kind")} = 'rental' or ${r("billingInterval")} = 'on_close'),
  check (${r("blockedUntil")} >= ${r("endsAt")}),
  check (${r("kind")} = 'block' or (${r("partyType")} is not null and ${r("partyId")} is not null
    and ${r("unit")} is not null and ${r("units")} is not null and ${r("unitPrice")} is not null and ${r("currency")} is not null))
);
create index if not exists ${index("rentals", "tenant_idx")} on ${rentals} (${r("tenant")}, ${r("status")}, ${r("startsAt")} desc);
create index if not exists ${index("rentals", "asset_idx")} on ${rentals} (${r("asset")}, ${r("startsAt")});
create index if not exists ${index("rentals", "party_idx")} on ${rentals} (${r("tenant")}, ${r("partyType")}, ${r("partyId")});
create index if not exists ${index("rentals", "rate_idx")} on ${rentals} (${r("rate")}) where ${r("rate")} is not null;
create index if not exists ${index("rentals", "billing_idx")} on ${rentals} (${r("tenant")}, ${r("billedThrough")})
  where ${r("billingInterval")} <> 'on_close' and ${r("status")} in ('checked_out', 'returned');${rentalOverlap(ctx)}
${lockTable(rentals, { read: true })}
${readPolicy("rentals", rentals, r("tenant"))}

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table if not exists ${lines} (
  ${n("id")} uuid primary key default gen_random_uuid(),
  ${n("tenant")} ${ctx.idType} not null,
  ${n("rental")} uuid not null references ${rentals} (${r("id")}) on delete cascade,
  ${n("kind")} text not null check (${n("kind")} in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  ${n("description")} text not null check (length(${n("description")}) between 1 and 500),
  ${n("quantity")} numeric not null default 1 check (${n("quantity")} > 0),
  ${n("unitPrice")} bigint not null,
  ${n("amount")} bigint not null,
  ${n("currency")} char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  ${n("transaction")} uuid,
  -- The invoice the line went on, for a rental billed every period.
  ${n("invoice")} uuid,
  ${n("createdBy")} uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  ${n("createdAt")} timestamptz not null default clock_timestamp(),
  check ((${n("kind")} = 'discount') = (${n("amount")} < 0) or ${n("amount")} = 0)
);
create index if not exists ${index("lines", "created_idx")} on ${lines} (${n("rental")}, ${n("createdAt")});
create index if not exists ${index("lines", "tenant_idx")} on ${lines} (${n("tenant")}, ${n("kind")});
create index if not exists ${index("lines", "transaction_idx")} on ${lines} (${n("transaction")}) where ${n("transaction")} is not null;
${lockTable(lines, { read: true })}
${readPolicy("lines", lines, n("tenant"))}

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table if not exists ${periods} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("rental")} uuid not null references ${rentals} (${r("id")}) on delete cascade,
  ${d("periodStart")} timestamptz not null,
  ${d("periodEnd")} timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  ${d("days")} integer not null check (${d("days")} >= 0),
  ${d("nominalDays")} integer not null check (${d("nominalDays")} >= 1),
  ${d("amount")} bigint not null check (${d("amount")} >= 0),
  ${d("currency")} char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  ${d("invoice")} uuid,
  ${d("createdBy")} uuid,
  ${d("createdAt")} timestamptz not null default now(),
  check (${d("periodEnd")} > ${d("periodStart")}),
  unique (${d("rental")}, ${d("periodStart")})
);
create index if not exists ${index("periods", "tenant_idx")} on ${periods} (${d("tenant")}, ${d("periodStart")} desc);
create index if not exists ${index("periods", "invoice_idx")} on ${periods} (${d("invoice")}) where ${d("invoice")} is not null;
${lockTable(periods, { read: true })}
${readPolicy("periods", periods, d("tenant"))}
`;
}

/** Moves the rentals of a merged party to the record it merged into. */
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
        table: ctx.table("rentals"),
        type: ctx.col("rentals", "partyType"),
        id: ctx.col("rentals", "partyId"),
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
        `blocks.rentals needs the ${needed} tables; ${needed} can't be in custom mode`,
      );
    }
  }

  return `${schemaPreamble(ctx)}
-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.
${tables(ctx)}${rentalsFunctions(ctx)}${rentalsBilling(ctx)}${rentalsExtensionsSql(ctx)}${partyMerges(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("rentals", RENTAL_RESERVED),
  ).contract;

  return [
    ...RENTALS_EXTENSIONS_CONTRACT,
    { name: "save_rental_rate", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "list_rental_rates",
      args: ["{id}", "uuid", "boolean"],
      returns: "jsonb",
    },
    {
      name: "quote_rental",
      args: ["{id}", "uuid", "timestamptz", "timestamptz", "uuid"],
      returns: "jsonb",
    },
    {
      name: "list_available_rental_assets",
      args: ["{id}", "text", "timestamptz", "timestamptz", "integer"],
      returns: "jsonb",
    },
    {
      name: "create_rental",
      args: [
        "{id}",
        "uuid",
        "text",
        "text",
        "timestamptz",
        "timestamptz",
        "jsonb",
        ...extra,
      ],
      returns: "jsonb",
    },
    {
      name: "block_rental_asset",
      args: ["{id}", "uuid", "timestamptz", "timestamptz", "text"],
      returns: "jsonb",
    },
    { name: "confirm_rental", args: ["uuid"], returns: "jsonb" },
    { name: "extend_rental", args: ["uuid", "timestamptz"], returns: "jsonb" },
    { name: "check_out_rental", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "check_in_rental", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "add_rental_line",
      args: ["uuid", "text", "text", "numeric", "bigint"],
      returns: "jsonb",
    },
    { name: "close_rental", args: ["uuid", "boolean"], returns: "jsonb" },
    {
      name: "cancel_rental",
      args: ["uuid", "text", "bigint"],
      returns: "jsonb",
    },
    {
      name: "record_rental_payment",
      args: ["uuid", "bigint", "timestamptz", "text"],
      returns: "jsonb",
    },
    { name: "get_rental", args: ["uuid"], returns: "jsonb" },
    { name: "list_rentals", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "list_rental_lines", args: ["uuid"], returns: "jsonb" },
    {
      name: "run_rental_billing",
      args: ["{id}", "date", "boolean", "uuid"],
      returns: "jsonb",
    },
    { name: "list_rental_periods", args: ["uuid"], returns: "jsonb" },
  ];
}

export const RENTALS: BlockSqlDefinition = {
  name: "rentals",
  scopes: ["tenant"],
  title: "Rentals",
  description:
    "Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.",
  requires: ["memberships", "permissions", "subjects", "assets", "ledger"],
  integrates: ["outbox", "audit", "invoices"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 2,
  names: NAMES,
  contract,
  build,
  upgrades: [
    {
      from: 1,
      description:
        "rental_rates and rentals gain billing_interval (on_close by default, or day, week or month), rentals gains billing_anchor and billed_until, rental_lines gains invoice_id, and the rental_periods table, run_rental_billing, list_rental_periods and bill_due_rentals are new. A rental billed every period drafts an invoice for each run through the invoices block. Existing rentals keep billing on close.",
      sql: () => "",
    },
  ],
  contributes: {
    housekeeping: (own) =>
      own.mode !== "custom" && own.installed("invoices")
        ? [
            {
              job: own.fnName("bill_due_rentals"),
              function: own.fn("bill_due_rentals"),
              every: "1 hour",
            },
          ]
        : [],
  },
};
