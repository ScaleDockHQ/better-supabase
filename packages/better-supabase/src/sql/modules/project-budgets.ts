import type { ProjectBudgetsEvents } from "../../blocks/project-budgets/events.ts";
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
import { moduleOperations } from "./permissions-model.ts";
import {
  billingFunctionsSql,
  billingTablesSql,
} from "./project-budgets-billing.ts";
import {
  PROJECT_BUDGET_RESERVED,
  projectBudgetFunctions,
} from "./project-budgets-functions.ts";

const BUDGET_PAYLOAD = [
  "organizationId",
  "id",
  "projectId",
  "currency",
  "mode",
] as const;

const CHANGE_PAYLOAD = ["organizationId", "id", "budgetId", "kind"] as const;

const EVENTS: BlockSqlEvents<ProjectBudgetsEvents> = {
  "project_budget.created": {
    subject: "project-budgets",
    payload: BUDGET_PAYLOAD,
  },
  "project_budget.updated": {
    subject: "project-budgets",
    payload: BUDGET_PAYLOAD,
  },
  "project_budget.deleted": {
    subject: "project-budgets",
    payload: BUDGET_PAYLOAD,
  },
  "change_order.created": { subject: "change-orders", payload: CHANGE_PAYLOAD },
  "change_order.submitted": {
    subject: "change-orders",
    payload: CHANGE_PAYLOAD,
  },
  "change_order.approved": {
    subject: "change-orders",
    payload: CHANGE_PAYLOAD,
  },
  "change_order.rejected": {
    subject: "change-orders",
    payload: CHANGE_PAYLOAD,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    project_budget: { table: "budgets", singular: "project_budget" },
  },
  events: EVENTS,
  tables: {
    budgets: {
      name: "project_budgets",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        project: "project_id",
        name: "name",
        currency: "currency",
        hoursBudget: "hours_budget",
        amountBudget: "amount_budget",
        warnBps: "warn_bps",
        stopBps: "stop_bps",
        mode: "mode",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    billingMethods: {
      name: "project_billing_methods",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        budget: "budget_id",
        tenant: "tenant_id",
        method: "method",
        card: "hours_card_id",
        fee: "fee",
        interval: "interval",
        startsOn: "starts_on",
        endsOn: "ends_on",
        lastBilledPeriod: "last_billed_period",
        updatedAt: "updated_at",
      },
    },
    phaseFees: {
      name: "project_phase_fees",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        budget: "budget_id",
        position: "position",
        label: "label",
        amount: "amount",
        completedAt: "completed_at",
        billedAt: "billed_at",
      },
    },
    changeOrders: {
      name: "project_change_orders",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        budget: "budget_id",
        number: "number",
        title: "title",
        kind: "kind",
        hours: "hours",
        amount: "amount",
        reason: "reason",
        status: "status",
        submittedAt: "submitted_at",
        decidedBy: "decided_by",
        decidedAt: "decided_at",
        decisionNote: "decision_note",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
    budgetLines: {
      name: "project_budget_lines",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        budget: "budget_id",
        position: "position",
        kind: "kind",
        label: "label",
        task: "task_id",
        user: "user_id",
        hours: "hours",
        amount: "amount",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const tasks = ctx.of("tasks");
  const budgets = ctx.table("budgets");
  const lines = ctx.table("budgetLines");
  const b = (column: string): string => ctx.col("budgets", column);
  const l = (column: string): string => ctx.col("budgetLines", column);
  const read = ctx.permission("read", moduleOperations("project-budgets").read);
  const project = `${tasks.table("projects")} (${tasks.col("projects", "id")})`;

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table if not exists ${budgets} (
  ${b("id")} uuid primary key default gen_random_uuid(),
  ${b("tenant")} ${ctx.idType} not null,
  ${b("project")} uuid not null unique references ${project} on delete cascade,
  ${b("name")} text not null default 'Budget' check (length(${b("name")}) between 1 and 200),
  ${b("currency")} char(3) not null check (${b("currency")} ~ '^[A-Z]{3}$'),
  ${b("hoursBudget")} numeric check (${b("hoursBudget")} is null or ${b("hoursBudget")} >= 0),
  ${b("amountBudget")} bigint check (${b("amountBudget")} is null or ${b("amountBudget")} >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  ${b("warnBps")} integer not null default 8000 check (${b("warnBps")} between 1 and 100000),
  ${b("stopBps")} integer not null default 10000 check (${b("stopBps")} between 1 and 100000),
  ${b("mode")} text not null default 'warn' check (${b("mode")} in ('ignore', 'warn', 'stop')),
  ${b("createdBy")} uuid,
  ${b("createdAt")} timestamptz not null default now(),
  ${b("updatedAt")} timestamptz not null default now(),
  check (${b("warnBps")} <= ${b("stopBps")})
);
create index if not exists ${index("budgets", "tenant_idx")} on ${budgets} (${b("tenant")}, ${b("createdAt")} desc);
${lockTable(budgets, { read: true })}
${readPolicy("budgets", budgets, b("tenant"))}

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table if not exists ${lines} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("budget")} uuid not null references ${budgets} (${b("id")}) on delete cascade,
  ${l("position")} integer not null check (${l("position")} >= 0),
  ${l("kind")} text not null check (${l("kind")} in ('task', 'role')),
  ${l("label")} text not null check (length(${l("label")}) between 1 and 200),
  ${l("task")} uuid,
  ${l("user")} uuid,
  ${l("hours")} numeric check (${l("hours")} is null or ${l("hours")} >= 0),
  ${l("amount")} bigint check (${l("amount")} is null or ${l("amount")} >= 0),
  unique (${l("budget")}, ${l("position")}),
  check ((${l("kind")} = 'task' and ${l("task")} is not null and ${l("user")} is null)
    or (${l("kind")} = 'role' and ${l("user")} is not null and ${l("task")} is null))
);
${lockTable(lines, { read: true })}
${readPolicy("budgetLines", lines, l("tenant"))}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const tasks = ctx.of("tasks");

  if (!tasks.hasTable("projects")) {
    throw new TypeError(
      "blocks.project-budgets needs the tasks projects table; turn projects on in tasks",
    );
  }

  const rates = ctx.of("billable-time");

  if (rates.mode === "custom" || !rates.has("rates", "cost")) {
    throw new TypeError(
      "blocks.project-budgets needs the billable-time rate card with its cost column",
    );
  }

  return `${schemaPreamble(ctx)}
-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.
${tables(ctx)}${billingTablesSql(ctx)}${projectBudgetFunctions(ctx)}${billingFunctionsSql(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("budgets", PROJECT_BUDGET_RESERVED),
  ).contract;

  return [
    {
      name: "save_project_budget",
      args: ["{id}", "uuid", "jsonb", "jsonb", ...extra],
      returns: "jsonb",
    },
    { name: "get_project_budget", args: ["uuid"], returns: "jsonb" },
    { name: "list_project_budgets", args: ["{id}"], returns: "jsonb" },
    { name: "delete_project_budget", args: ["uuid"], returns: "jsonb" },
    { name: "project_profitability", args: ["uuid"], returns: "jsonb" },
    {
      name: "check_project_budget",
      args: ["uuid", "numeric", "bigint"],
      returns: "jsonb",
    },
    {
      name: "project_unbilled_ageing",
      args: ["uuid", "date"],
      returns: "jsonb",
    },
    { name: "project_billing_preview", args: ["uuid"], returns: "jsonb" },
    {
      name: "save_project_billing_method",
      args: ["{id}", "uuid", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_project_billing_method", args: ["uuid"], returns: "jsonb" },
    { name: "update_project_phase", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "create_change_order",
      args: ["{id}", "uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "decide_change_order",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_change_orders", args: ["uuid", "text"], returns: "jsonb" },
  ];
}

export const PROJECT_BUDGETS: BlockSqlDefinition = {
  name: "project-budgets",
  scopes: ["tenant"],
  title: "Project budgets",
  description:
    "Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.",
  requires: [
    "memberships",
    "permissions",
    "tasks",
    "time-entries",
    "billable-time",
  ],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
  internal: ["project_budget_figures"],
};
