import type { ContractsEvents } from "../../blocks/contracts/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { link } from "../links.ts";
import { statesCheck } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import {
  contractConversions,
  contractConversionsSql,
} from "./contracts-conversions.ts";
import {
  contractsCoverageDecisionsContract,
  contractsCoverageDecisionsSql,
} from "./contracts-coverage-decisions.ts";
import {
  coverageTablesSql,
  entitlementFunctionsSql,
} from "./contracts-entitlements.ts";
import { contractsFunctions } from "./contracts-functions.ts";
import { CONTRACT_MACHINES } from "./contracts-machines.ts";
import { CONTRACT_RESERVED, keepsContract } from "./contracts-shared.ts";
import { contractDocuments } from "./document-contributions.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const CONTRACT_PAYLOAD = [
  "organizationId",
  "contractId",
  "title",
  "status",
] as const;

const OBLIGATION_PAYLOAD = [
  "organizationId",
  "obligationId",
  "contractId",
  "status",
] as const;

const COVERAGE_PAYLOAD = [
  "organizationId",
  "coverageId",
  "contractId",
  "source",
  "assetId",
  "version",
] as const;

const EVENTS: BlockSqlEvents<ContractsEvents> = {
  "contract.created": { subject: "contracts", payload: CONTRACT_PAYLOAD },
  "contract.updated": { subject: "contracts", payload: CONTRACT_PAYLOAD },
  "contract.status_changed": {
    subject: "contracts",
    payload: [
      "organizationId",
      "contractId",
      "status",
      "previousStatus",
      "from",
      "to",
      "transition",
    ],
  },
  "contract.renewed": {
    subject: "contracts",
    payload: ["organizationId", "contractId", "endsOn", "renewedCount"],
  },
  "contract_obligation.created": {
    subject: "obligations",
    payload: OBLIGATION_PAYLOAD,
  },
  "contract_obligation.updated": {
    subject: "obligations",
    payload: OBLIGATION_PAYLOAD,
  },
  "contract_obligation.status_changed": {
    subject: "obligations",
    payload: [...OBLIGATION_PAYLOAD, "from", "to", "transition"],
  },
  "contract_coverage.activated": {
    subject: "coverages",
    payload: COVERAGE_PAYLOAD,
  },
  "contract_coverage.override_applied": {
    subject: "coverages",
    payload: ["organizationId", "coverageId", "line", "override"],
  },
};

const NAMES: BlockSqlNames = {
  links: [
    link(
      "fromQuote",
      "conversion",
      "contract",
      "quotes",
      "quote",
      "contract_from_quote",
    ),
  ],
  entities: {
    contract: {
      table: "contracts",
      singular: "contract",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "write" },
        search: { title: "title", body: [] },
      },
    },
    contract_obligation: {
      table: "obligations",
      singular: "contract_obligation",
      keyed: true,
    },
    contract_coverage: {
      table: "coverages",
      singular: "contract_coverage",
      plural: "contract_coverages",
    },
  },
  events: EVENTS,
  options: ["reminderDays"],
  tables: {
    contracts: {
      name: "contracts",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        title: "title",
        description: "description",
        counterpartyType: "counterparty_type",
        counterpartyId: "counterparty_id",
        owner: "owner_id",
        status: "status",
        value: "value",
        currency: "currency",
        startsOn: "starts_on",
        endsOn: "ends_on",
        autoRenew: "auto_renew",
        renewalMonths: "renewal_months",
        noticeDays: "notice_days",
        renewedCount: "renewed_count",
        signatureRequest: "signature_request_id",
        signedAt: "signed_at",
        terminatedAt: "terminated_at",
        terminationReason: "termination_reason",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: [
        "description",
        "counterpartyType",
        "counterpartyId",
        "value",
        "currency",
        "renewedCount",
        "signedAt",
        "terminatedAt",
        "terminationReason",
        "createdBy",
        "updatedAt",
      ],
      typed: ["status"],
    },
    obligations: {
      name: "contract_obligations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        contract: "contract_id",
        title: "title",
        description: "description",
        dueOn: "due_on",
        owner: "owner_id",
        status: "status",
        completedAt: "completed_at",
        completedBy: "completed_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: ["description", "completedAt", "completedBy", "updatedAt"],
      typed: ["status"],
    },
    coverages: {
      name: "contract_coverages",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        contract: "contract_id",
        source: "source",
        asset: "asset_id",
        label: "label",
        coversLabour: "covers_labour",
        coversParts: "covers_parts",
        coversTravel: "covers_travel",
        priceRule: "price_rule",
        discountBps: "discount_bps",
        rateAmount: "rate_amount",
        rateCurrency: "rate_currency",
        days: "days",
        hoursFrom: "hours_from",
        hoursTo: "hours_to",
        timeZone: "time_zone",
        slaPolicy: "sla_policy_id",
        priority: "priority",
        startsOn: "starts_on",
        endsOn: "ends_on",
        version: "version",
        status: "status",
        approvedBy: "approved_by",
        approvedAt: "approved_at",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    contractAssets: {
      name: "contract_assets",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        contract: "contract_id",
        asset: "asset_id",
        createdAt: "created_at",
      },
    },
    coverageDecisions: {
      name: "coverage_decisions",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        workLineType: "work_line_type",
        workLineId: "work_line_id",
        coverage: "coverage_id",
        payerType: "payer_type",
        payerId: "payer_id",
        amount: "amount",
        currency: "currency",
        overriddenBy: "overridden_by",
        overrideReason: "override_reason",
        decidedAt: "decided_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const contracts = ctx.table("contracts");
  const obligations = ctx.table("obligations");
  const c = (column: string): string => ctx.col("contracts", column);
  const o = (column: string): string => ctx.col("obligations", column);
  const signatures = ctx.of("signatures");
  const read = ctx.permission("read", moduleOperations("contracts").read);

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  // Column lines, left out when the app's table doesn't keep the column.
  const kept = (
    keeps: (column: string) => boolean,
    lines: readonly (readonly [column: string, line: () => string])[],
  ): string =>
    lines
      .filter(([column]) => keeps(column))
      .map(([, line]) => `\n  ${line()}`)
      .join("");

  const contract = (column: string): boolean => keepsContract(ctx, column);

  const obligation = (column: string): boolean =>
    ctx.has("obligations", column);

  return `
create table if not exists ${contracts} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("title")} text not null check (length(${c("title")}) between 1 and 200),${kept(
    contract,
    [
      [
        "description",
        () =>
          `${c("description")} text check (${c("description")} is null or length(${c("description")}) <= 10000),`,
      ],
      [
        "counterpartyType",
        () => `-- The other party: a registered subject (a company or person of the parties block, say).
  ${c("counterpartyType")} text,
  ${c("counterpartyId")} text,`,
      ],
    ],
  )}
  ${c("owner")} uuid,
  ${c("status")} text not null default 'draft' check (${statesCheck(ctx, CONTRACT_MACHINES, "contracts")}),${kept(
    contract,
    [
      [
        "value",
        () => `-- The contract value in minor units of currency.
  ${c("value")} bigint check (${c("value")} is null or ${c("value")} >= 0),
  ${c("currency")} text check (${c("currency")} is null or ${c("currency")} ~ '^[A-Z]{3}$'),`,
      ],
    ],
  )}
  ${c("startsOn")} date,
  ${c("endsOn")} date,
  ${c("autoRenew")} boolean not null default false,
  -- How far an auto-renewal moves ends_on.
  ${c("renewalMonths")} integer not null default 12 check (${c("renewalMonths")} between 1 and 120),
  -- How many days before ends_on notice of termination is due.
  ${c("noticeDays")} integer not null default 30 check (${c("noticeDays")} between 0 and 3650),${kept(
    contract,
    [
      [
        "renewedCount",
        () => `${c("renewedCount")} integer not null default 0,`,
      ],
    ],
  )}
  ${c("signatureRequest")} uuid${signatures.owns("requests") ? ` references ${signatures.table("requests")} (${signatures.col("requests", "id")}) on delete set null` : ""},${kept(
    contract,
    [
      ["signedAt", () => `${c("signedAt")} timestamptz,`],
      ["terminatedAt", () => `${c("terminatedAt")} timestamptz,`],
      [
        "terminationReason",
        () =>
          `${c("terminationReason")} text check (${c("terminationReason")} is null or length(${c("terminationReason")}) <= 2000),`,
      ],
      ["createdBy", () => `${c("createdBy")} uuid,`],
    ],
  )}
  ${c("createdAt")} timestamptz not null default now(),${kept(contract, [
    [
      "updatedAt",
      () => `${c("updatedAt")} timestamptz not null default now(),`,
    ],
    [
      "counterpartyType",
      () =>
        `check ((${c("counterpartyType")} is null) = (${c("counterpartyId")} is null)),`,
    ],
    [
      "value",
      () => `check ((${c("value")} is null) = (${c("currency")} is null)),`,
    ],
  ])}
  check (${c("endsOn")} is null or ${c("startsOn")} is null or ${c("endsOn")} >= ${c("startsOn")}),
  unique (${c("tenant")}, ${c("id")})
);${ctx.owns("contracts") ? "" : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("contracts").name}_tenant_id_key`)} on ${contracts} (${c("tenant")}, ${c("id")});`}
create index if not exists ${name("contracts", "status_idx")} on ${contracts} (${c("tenant")}, ${c("status")}, ${c("endsOn")});
create index if not exists ${name("contracts", "created_idx")} on ${contracts} (${c("tenant")}, ${c("createdAt")} desc, ${c("id")} desc);
${contract("counterpartyType") ? `create index if not exists ${name("contracts", "counterparty_idx")} on ${contracts} (${c("tenant")}, ${c("counterpartyType")}, ${c("counterpartyId")}) where ${c("counterpartyType")} is not null;\n` : ""}create index if not exists ${name("contracts", "owner_idx")} on ${contracts} (${c("tenant")}, ${c("owner")}) where ${c("owner")} is not null;
create index if not exists ${name("contracts", "signature_idx")} on ${contracts} (${c("signatureRequest")}) where ${c("signatureRequest")} is not null;
${lockModuleTable(ctx, "contracts", { read: true })}
drop policy if exists ${name("contracts", "read")} on ${contracts};
${renderPolicy(makePolicy({ table: contracts, name: name("contracts", "read"), command: "select", roles: ["authenticated"], using: `${c("owner")} = (select auth.uid()) or ${ctx.scope.check(c("tenant"), read)}` }), { target: contracts })}

create table if not exists ${obligations} (
  ${o("id")} uuid primary key default gen_random_uuid(),
  ${o("tenant")} ${ctx.idType} not null,
  ${o("contract")} uuid not null,
  ${o("title")} text not null check (length(${o("title")}) between 1 and 200),${kept(
    obligation,
    [
      [
        "description",
        () =>
          `${o("description")} text check (${o("description")} is null or length(${o("description")}) <= 4000),`,
      ],
    ],
  )}
  ${o("dueOn")} date,
  ${o("owner")} uuid,
  ${o("status")} text not null default 'open' check (${statesCheck(ctx, CONTRACT_MACHINES, "obligations")}),${kept(
    obligation,
    [
      ["completedAt", () => `${o("completedAt")} timestamptz,`],
      ["completedBy", () => `${o("completedBy")} uuid,`],
    ],
  )}
  ${o("createdAt")} timestamptz not null default now(),${kept(obligation, [
    [
      "updatedAt",
      () => `${o("updatedAt")} timestamptz not null default now(),`,
    ],
  ])}
  foreign key (${o("tenant")}, ${o("contract")}) references ${contracts} (${c("tenant")}, ${c("id")}) on delete cascade
);
create index if not exists ${name("obligations", "parent_idx")} on ${obligations} (${o("tenant")}, ${o("contract")}, ${o("dueOn")});
create index if not exists ${name("obligations", "owner_idx")} on ${obligations} (${o("tenant")}, ${o("owner")}, ${o("dueOn")}) where ${o("owner")} is not null;
create index if not exists ${name("obligations", "due_idx")} on ${obligations} (${o("tenant")}, ${o("dueOn")}) where ${o("status")} = 'open';
${lockModuleTable(ctx, "obligations", { read: true })}
drop policy if exists ${name("obligations", "read")} on ${obligations};
${renderPolicy(makePolicy({ table: obligations, name: name("obligations", "read"), command: "select", roles: ["authenticated"], using: `${o("owner")} = (select auth.uid()) or ${ctx.scope.check(o("tenant"), read)}` }), { target: obligations })}
`;
}

/** Moves the contracts of a merged counterparty to the record it merged into. */
function counterpartyMerges(ctx: BlockSqlContext): string {
  if (!keepsContract(ctx, "counterpartyType")) {
    return "";
  }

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
        table: ctx.table("contracts"),
        type: ctx.col("contracts", "counterpartyType"),
        id: ctx.col("contracts", "counterpartyId"),
      },
      "v_type",
    ),
  );
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  for (const needed of ["signatures", "versions", "reminders"]) {
    if (ctx.of(needed).mode === "custom") {
      throw new TypeError(
        `blocks.contracts needs the ${needed} tables; ${needed} can't be in custom mode`,
      );
    }
  }

  return `${schemaPreamble(ctx)}
-- Contracts: a lifecycle from draft to signed, renewal terms with reminders
-- before the notice deadline, and obligations with due dates and owners.
${tables(ctx)}${coverageTablesSql(ctx)}${contractsFunctions(ctx)}${entitlementFunctionsSql(ctx)}${contractConversionsSql(ctx)}${counterpartyMerges(ctx)}${contractsCoverageDecisionsSql(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("contracts", CONTRACT_RESERVED),
  ).contract;

  return [
    {
      name: "create_contract",
      args: ["{id}", "jsonb", ...extra],
      returns: "jsonb",
    },
    {
      name: "update_contract",
      args: ["uuid", "jsonb", ...extra],
      returns: "jsonb",
    },
    {
      name: "transition_contract",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "send_contract_for_signature",
      args: ["uuid", "uuid[]", "text", "text"],
      returns: "jsonb",
    },
    ...contractConversions(ctx),
    { name: "get_contract", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_contracts",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "uuid",
        "date",
        "timestamptz",
        "uuid",
        "integer",
      ],
      returns: "jsonb",
    },
    { name: "page_contracts", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "page_contract_obligations",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "upsert_contract_obligation",
      args: ["uuid", "text", "date", "uuid", "text", "uuid"],
      returns: "jsonb",
    },
    {
      name: "set_contract_obligation_status",
      args: ["uuid", "text"],
      returns: "jsonb",
    },
    { name: "delete_contract_obligation", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_contract_obligations",
      args: ["{id}", "uuid", "uuid", "boolean", "date", "integer"],
      returns: "jsonb",
    },
    { name: "run_contract_renewals", args: ["date"], returns: "jsonb" },
    {
      name: "resolve_entitlement",
      args: ["{id}", "text", "text", "uuid", "timestamptz", "text"],
      returns: "jsonb",
    },
    {
      name: "entitlement_price",
      args: [
        "{id}",
        "text",
        "bigint",
        "text",
        "text",
        "uuid",
        "timestamptz",
        "text",
        "text",
      ],
      returns: "jsonb",
    },
    {
      name: "save_contract_coverage",
      args: ["{id}", "jsonb", "uuid"],
      returns: "jsonb",
    },
    { name: "revise_contract_coverage", args: ["uuid"], returns: "jsonb" },
    { name: "approve_contract_coverage", args: ["uuid"], returns: "jsonb" },
    { name: "activate_contract_coverage", args: ["uuid"], returns: "jsonb" },
    {
      name: "grant_warranty",
      args: ["{id}", "uuid", "integer", "date", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "list_contract_coverages",
      args: ["{id}", "uuid", "uuid", "text", "integer"],
      returns: "jsonb",
    },
    ...contractsCoverageDecisionsContract(),
  ];
}

export const CONTRACTS: BlockSqlDefinition = {
  contributes: { "document-links": contractDocuments },
  internal: [
    "contract_apply_status",
    "contract_schedule_renewal",
    "contract_signature_settled",
  ],
  name: "contracts",
  scopes: ["tenant"],
  title: "Contracts",
  description:
    "Contracts with counterparties from draft through review and signature to active, expired or terminated, built on signatures, versions and reminders. Values are bigint minor units; renewal terms (auto-renew, renewal period, notice days) schedule a reminder before the notice deadline; obligations carry due dates and owners.",
  requires: [
    "memberships",
    "permissions",
    "subjects",
    "versions",
    "signatures",
    "reminders",
  ],
  integrates: ["document-links", "quotes", "outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contract,
  machines: CONTRACT_MACHINES,
  build,
};
