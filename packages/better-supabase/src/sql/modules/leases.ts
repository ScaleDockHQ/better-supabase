import type { LeasesEvents } from "../../blocks/leases/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  accountingContributions,
  accountingSourcesSql,
} from "../accounting-sources-sql.ts";
import { ensureExclusion } from "../exclusion.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { leaseAccountingSources } from "./leases-accounting.ts";
import {
  LEASES_EXTENSIONS_CONTRACT,
  leasesExtensionsSql,
} from "./leases-extensions.ts";
import { LEASE_RESERVED, leasesFunctions } from "./leases-functions.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const LEASE_PAYLOAD = [
  "organizationId",
  "id",
  "unitId",
  "partyType",
  "partyId",
  "status",
  "startsOn",
  "endsOn",
  "rent",
  "currency",
] as const;

const CHARGE_PAYLOAD = [
  "organizationId",
  "id",
  "leaseId",
  "periodStart",
  "periodEnd",
  "amount",
  "currency",
  "transactionId",
] as const;

const EVENTS: BlockSqlEvents<LeasesEvents> = {
  "lease.created": { subject: "leases", payload: LEASE_PAYLOAD },
  "lease.activated": { subject: "leases", payload: LEASE_PAYLOAD },
  "lease.renewed": { subject: "leases", payload: LEASE_PAYLOAD },
  "lease.terminated": { subject: "leases", payload: LEASE_PAYLOAD },
  "lease.charged": { subject: "lease-charges", payload: CHARGE_PAYLOAD },
  "lease.paid": {
    subject: "leases",
    payload: ["organizationId", "id", "transactionId", "amount", "currency"],
  },
  "lease.end_reminded": {
    subject: "leases",
    payload: ["organizationId", "id"],
  },
};

const NAMES: BlockSqlNames = {
  hooks: ["before_lease_rent_post", "after_lease_rent_post"],
  entities: {
    lease: {
      table: "leases",
      singular: "lease",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "manage" },
        search: { title: "title", body: [] },
      },
    },
  },
  events: EVENTS,
  options: ["noOverlap", "billing", "dueEvents"],
  tables: {
    leases: {
      name: "leases",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        unit: "unit_id",
        partyType: "party_type",
        partyId: "party_id",
        title: "title",
        status: "status",
        startsOn: "starts_on",
        endsOn: "ends_on",
        rent: "rent",
        currency: "currency",
        frequency: "frequency",
        deposit: "deposit",
        depositHold: "deposit_hold_id",
        renewedAt: "renewed_at",
        terminatedOn: "terminated_on",
        terminationReason: "termination_reason",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: ["renewedAt", "terminationReason", "metadata"],
      typed: ["status", "frequency"],
    },
    charges: {
      name: "lease_charges",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        lease: "lease_id",
        periodStart: "period_start",
        periodEnd: "period_end",
        amount: "amount",
        currency: "currency",
        transaction: "transaction_id",
        createdAt: "created_at",
      },
      optional: ["createdAt"],
    },
    indexations: {
      name: "lease_indexations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        lease: "lease_id",
        effectiveOn: "effective_on",
        previousRent: "previous_rent",
        newRent: "new_rent",
        note: "note",
        createdAt: "created_at",
      },
    },
    parties: {
      name: "lease_parties",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        lease: "lease_id",
        partyType: "party_type",
        partyId: "party_id",
        role: "role",
        createdAt: "created_at",
      },
    },
    rentFreePeriods: {
      name: "lease_rent_free_periods",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        lease: "lease_id",
        startsOn: "starts_on",
        endsOn: "ends_on",
        reason: "reason",
        createdAt: "created_at",
      },
    },
  },
};

/** The exclusion that keeps a unit's active leases from overlapping. */
function leaseOverlap(ctx: BlockSqlContext): string {
  if (!ctx.flag("noOverlap", false) || !ctx.owns("leases")) {
    return "";
  }

  const l = (column: string): string => ctx.col("leases", column);

  return `\n${ensureExclusion(
    ctx.table("leases"),
    ctx.naming.rename("leases_no_overlap_excl"),
    [
      { expression: l("unit"), operator: "=" },
      {
        expression: `daterange(${l("startsOn")}, coalesce(${l("endsOn")}, 'infinity'::date), '[)')`,
        operator: "&&",
      },
    ],
    `${l("status")} = 'active'`,
  )}`;
}

function tables(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const assets = ctx.of("assets");
  const leases = ctx.table("leases");
  const charges = ctx.table("charges");
  const l = (column: string): string => ctx.col("leases", column);
  const c = (column: string): string => ctx.col("charges", column);
  const ops = moduleOperations("leases");
  const read = ctx.permission("read", ops.read);
  const unit = `${assets.table("assets")} (${assets.col("assets", "id")})`;

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  // A column definition, left out when the app maps the column to null.
  const column = (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has(table, logical)
      ? `\n  ${definition(ctx.col(table, logical))},`
      : "";

  return `
create table if not exists ${leases} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("unit")} uuid not null references ${unit} on delete restrict,
  -- The party renting the unit: a registered subject such as a contact.
  ${l("partyType")} text not null,
  ${l("partyId")} text not null,
  ${l("title")} text not null check (length(${l("title")}) between 1 and 200),
  ${l("status")} text not null default 'draft' check (${l("status")} in ('draft', 'active', 'ended', 'terminated')),
  ${l("startsOn")} date not null,
  -- Null runs the lease until it is terminated.
  ${l("endsOn")} date,
  -- Minor units of currency per period (ADR 0037).
  ${l("rent")} bigint not null check (${l("rent")} > 0),
  ${l("currency")} char(3) not null check (${l("currency")} ~ '^[A-Z]{3}$'),
  ${l("frequency")} text not null default 'monthly' check (${l("frequency")} in ('weekly', 'monthly', 'quarterly', 'yearly')),
  ${l("deposit")} bigint not null default 0 check (${l("deposit")} >= 0),
  -- The ledger hold that keeps the deposit aside while the lease runs.
  ${l("depositHold")} uuid,${column("leases", "renewedAt", (name) => `${name} timestamptz`)}
  ${l("terminatedOn")} date,${column("leases", "terminationReason", (name) => `${name} text check (${name} is null or length(${name}) <= 2000)`)}${column("leases", "metadata", (name) => `${name} jsonb not null default '{}'::jsonb`)}
  ${l("createdBy")} uuid,
  ${l("createdAt")} timestamptz not null default now(),
  ${l("updatedAt")} timestamptz not null default now(),
  check (${l("endsOn")} is null or ${l("endsOn")} > ${l("startsOn")})
);
create index if not exists ${index("leases", "tenant_idx")} on ${leases} (${l("tenant")}, ${l("status")}, ${l("startsOn")} desc);
create index if not exists ${index("leases", "unit_idx")} on ${leases} (${l("unit")});
create index if not exists ${index("leases", "party_idx")} on ${leases} (${l("tenant")}, ${l("partyType")}, ${l("partyId")});
create index if not exists ${index("leases", "deposit_hold_idx")} on ${leases} (${l("depositHold")}) where ${l("depositHold")} is not null;${leaseOverlap(ctx)}
${lockModuleTable(ctx, "leases", { read: true })}
drop policy if exists ${index("leases", "read")} on ${leases};
${renderPolicy(makePolicy({ table: leases, name: index("leases", "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(l("tenant"), read) }), { target: leases })}

-- One row per rent period posted to the ledger, so each period posts once.
create table if not exists ${charges} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("lease")} uuid not null references ${leases} (${l("id")}) on delete restrict,
  ${c("periodStart")} date not null,
  ${c("periodEnd")} date not null,
  ${c("amount")} bigint not null check (${c("amount")} > 0),
  ${c("currency")} char(3) not null,
  ${c("transaction")} uuid not null,${column("charges", "createdAt", (name) => `${name} timestamptz not null default now()`)}
  unique (${c("lease")}, ${c("periodStart")}),
  check (${c("periodEnd")} > ${c("periodStart")})
);${appUniqueIndex(ctx, "charges", ["lease", "periodStart"])}
create index if not exists ${index("charges", "tenant_idx")} on ${charges} (${c("tenant")}, ${c("periodStart")} desc);
create index if not exists ${index("charges", "transaction_idx")} on ${charges} (${c("transaction")});
${lockModuleTable(ctx, "charges", { read: true })}
drop policy if exists ${index("charges", "read")} on ${charges};
${renderPolicy(makePolicy({ table: charges, name: index("charges", "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), read) }), { target: charges })}

`;
}

/** Moves the leases of a merged party to the record it merged into. */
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
        table: ctx.table("leases"),
        type: ctx.col("leases", "partyType"),
        id: ctx.col("leases", "partyId"),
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
        `blocks.leases needs the ${needed} tables; ${needed} can't be in custom mode`,
      );
    }
  }

  return `${schemaPreamble(ctx)}
-- Leases: units (assets) let to parties, rent posted on the ledger once per
-- period, and deposits held through ledger holds.
${tables(ctx)}${leasesFunctions(ctx)}${leasesExtensionsSql(ctx)}${partyMerges(ctx)}${accountingSourcesSql(ctx, leaseAccountingSources(ctx))}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("leases", LEASE_RESERVED),
  ).contract;

  return [
    ...LEASES_EXTENSIONS_CONTRACT,
    {
      name: "create_lease",
      args: [
        "{id}",
        "uuid",
        "text",
        "text",
        "date",
        "bigint",
        "text",
        "text",
        "date",
        "bigint",
        "text",
        "jsonb",
        ...extra,
      ],
      returns: "jsonb",
    },
    { name: "activate_lease", args: ["uuid"], returns: "jsonb" },
    { name: "renew_lease", args: ["uuid", "date", "bigint"], returns: "jsonb" },
    {
      name: "terminate_lease",
      args: ["uuid", "date", "text", "bigint"],
      returns: "jsonb",
    },
    { name: "get_lease", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_leases",
      args: ["{id}", "text", "uuid", "text", "text", "integer"],
      returns: "jsonb",
    },
    {
      name: "post_due_rent",
      args: ["{id}", "date", "integer"],
      returns: "integer",
    },
    {
      name: "record_rent_payment",
      args: ["uuid", "bigint", "timestamptz", "text"],
      returns: "jsonb",
    },
    { name: "list_lease_charges", args: ["uuid", "integer"], returns: "jsonb" },
  ];
}

export const LEASES: BlockSqlDefinition = {
  name: "leases",
  scopes: ["tenant"],
  title: "Leases",
  description:
    "Leases of units (assets) to parties with rent in bigint minor units and a frequency, rent charges posted on the ledger once per period, deposits held through ledger holds, renewals and terminations. Maintenance requests are a tasks instance on the unit.",
  requires: ["memberships", "permissions", "subjects", "assets", "ledger"],
  integrates: ["outbox", "audit", "accounting"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  contributes: {
    accounting: (own) =>
      accountingContributions(own, leaseAccountingSources(own)),
  },
  contract,
  build,
};
