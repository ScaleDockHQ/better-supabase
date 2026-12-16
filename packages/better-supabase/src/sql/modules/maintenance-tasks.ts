import type { BlockSqlContext } from "../context.ts";
import type { MaintenanceSql } from "./maintenance-sql.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import { triggerGrant, userGrant } from "../shared.ts";
import { planView, requalify } from "./maintenance-functions.ts";

/** Where a due plan opens its work: `options.workItems`. */
const WORK_ITEMS = ["dispatch", "tasks"] as const;

/**
 * The tasks block's context when `options.workItems` is `"tasks"`, or
 * `undefined` for dispatch work orders. Throws for an unknown value, or for
 * `"tasks"` without the tasks tables.
 */
export function maintenanceTasks(
  ctx: BlockSqlContext,
): BlockSqlContext | undefined {
  const workItems = ctx.text("workItems", "dispatch");

  if (!WORK_ITEMS.some((value) => value === workItems)) {
    throw new TypeError(
      'blocks.maintenance.options.workItems must be "dispatch" or "tasks"',
    );
  }

  if (workItems === "dispatch") {
    return undefined;
  }

  if (!ctx.installed("tasks") || ctx.of("tasks").mode === "custom") {
    throw new TypeError(
      'blocks.maintenance.options.workItems "tasks" needs the tasks block with its tables',
    );
  }

  return ctx.of("tasks");
}

/** A plan's priority as a task priority (Linear's scale: 1 urgent to 4 low). */
const PRIORITY = `case v_plan.%s when 'urgent' then 1 when 'high' then 2 when 'normal' then 3 else 4 end`;

/**
 * Opens a task for each due plan and moves the plan on when its task closes:
 * `generate_maintenance_tasks` and the trigger on the tasks' items.
 */
export function maintenanceTaskFunctions(
  ctx: BlockSqlContext,
  q: MaintenanceSql,
  tasks: BlockSqlContext,
): string {
  const { fn, p, plans } = q;
  const w = (column: string): string => tasks.col("items", column);
  const items = tasks.table("items");
  const trigger = ctx.naming.rename("bsb_maintenance_task");
  const still = requalify(ctx, q, "auth.uid()");

  const live = ctx.has("plans", "archivedAt")
    ? ` and x.${p("archivedAt")} is null`
    : "";

  return `
-- Opens a task for every active plan that is due and has none open, with the
-- plan's title, priority and due date. It returns [{ planId, taskId }]. The
-- caller needs maintenance.manage and the tasks permission to create work
-- items. Run it on a schedule with the service role.
create or replace function ${fn("generate_maintenance_tasks")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan ${plans};
  v_view jsonb;
  v_task uuid;
  v_made jsonb := '[]'::jsonb;
begin
  if not ${q.allowed("generate_maintenance_tasks.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage maintenance plans")}
  end if;
  for v_plan in
    select * from ${plans} x
    where x.${p("tenant")} = generate_maintenance_tasks.tenant and x.${p("status")} = 'active'${live} and x.${p("task")} is null
    order by x.${p("nextDueAt")} nulls last, x.${p("id")}
    for update
  loop
    v_view := ${planView(ctx, q, "v_plan")};
    continue when not (v_view ->> 'due')::boolean;
    v_task := (${tasks.fn("create_task")}(
      v_plan.${p("tenant")},
      jsonb_strip_nulls(jsonb_build_object(
        'title', v_plan.${p("title")},
        'priority', ${PRIORITY.replace("%s", p("priority"))},
        'dueAt', v_plan.${p("nextDueAt")})),
      '{}'::uuid[]) ->> 'id')::uuid;
    update ${plans} x set ${p("task")} = v_task, ${p("updatedAt")} = now()
    where x.${p("id")} = v_plan.${p("id")}
    returning * into v_plan;
    ${q.recordPlan("maintenance_plan.task_opened", "v_plan", "maintenance task opened", `, 'taskId', v_plan.${p("task")}`)}
    v_made := v_made || jsonb_build_array(jsonb_build_object('planId', v_plan.${p("id")}, 'taskId', v_plan.${p("task")}));
  end loop;
  return v_made;
end;
$$;
${userGrant(`${fn("generate_maintenance_tasks")}(${ctx.idType})`)}

-- A plan's next due date moves when its task completes, and a task closed any
-- other way (canceled) frees the plan to open another one.
create or replace function ${fn("maintenance_task_closed")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_plan ${plans};
  v_done timestamptz;
  v_reading numeric;${still.declare}
begin
  ${loadRecordUnguarded(`select * into v_plan from ${plans} x where x.${p("task")} = new.${w("id")} for update;`, "return null;", "row being written")}
  if not ${tasks.is("items", "state", `new.${w("state")}`, ["completed"])} then
    update ${plans} x set ${p("task")} = null, ${p("updatedAt")} = now() where x.${p("id")} = v_plan.${p("id")};
    return null;
  end if;${still.check}
  v_done := coalesce(new.${w("closedAt")}, now());
  select ${q.meterTotal("z")} into v_reading from ${q.meters} z where z.${q.m("id")} = v_plan.${p("meter")};
  update ${plans} x set
    ${p("task")} = null,
    ${p("lastDoneAt")} = v_done,
    ${p("lastDoneValue")} = v_reading,
    ${p("nextDueAt")} = case x.${p("kind")}
      when 'time' then v_done + x.${p("everyDays")} * interval '1 day'
      when 'time_or_meter' then v_done + x.${p("everyDays")} * interval '1 day'
      -- Done early counts for the occurrence it was due on; done late skips the missed ones.
      when 'rrule' then ${q.nextOccurrence(`x.${p("dtstart")}`, `x.${p("tz")}`, `x.${p("rrule")}`, `greatest(v_done, coalesce(x.${p("nextDueAt")}, v_done))`)}
    end,
    ${p("updatedAt")} = now()
  where x.${p("id")} = v_plan.${p("id")}
  returning * into v_plan;
  ${q.recordPlan("maintenance_plan.task_completed", "v_plan", "maintenance task completed", `, 'taskId', new.${w("id")}`)}
  return null;
end;
$$;
${triggerGrant(`${fn("maintenance_task_closed")}()`)}
drop trigger if exists ${trigger} on ${items};
-- Not "of closed_at": the tasks block's own trigger sets it when the state moves.
create trigger ${trigger} after update on ${items}
  for each row when (old.${w("closedAt")} is null and new.${w("closedAt")} is not null)
  execute function ${fn("maintenance_task_closed")}();
`;
}
