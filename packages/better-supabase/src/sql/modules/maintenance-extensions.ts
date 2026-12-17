import type { BlockSqlContext } from "../context.ts";

import { maintenanceTasks } from "./maintenance-tasks.ts";

/**
 * B13 maintenance extensions: contract link on plans and per-plan + due-date
 * unique `maintenance_task_runs` (when `workItems: "tasks"`) so two runs in one
 * window create one task per due date.
 */
export function maintenanceExtensionsSql(ctx: BlockSqlContext): string {
  const plans = ctx.table("plans");
  const tc = ctx.col("plans", "tenant");
  const runs = `${ctx.schema}.maintenance_task_runs`;
  const hasTasks = maintenanceTasks(ctx) !== undefined;

  return `
-- B13: contract_id on maintenance plans
alter table ${plans}
  add column if not exists contract_id uuid;
${
  hasTasks
    ? `
create table if not exists ${runs} (
  id uuid primary key default gen_random_uuid(),
  ${tc} uuid not null,
  plan_id uuid not null references ${plans}(${ctx.col("plans", "id")}) on delete cascade,
  due_on date not null,
  task_id uuid not null,
  created_at timestamptz not null default now(),
  unique (plan_id, due_on)
);

alter table ${runs} enable row level security;
`
    : ""
}`;
}
