import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { leaveByEmployee } from "./leave-owner.ts";
import { byEmployee, entryEnded, entryLive } from "./time-entries-owner.ts";

/** The sources a payroll input check reads, as the run's builder found them. */
export interface PayrollCheckSources {
  readonly time: BlockSqlContext | undefined;
  readonly leave: BlockSqlContext | undefined;
  readonly zone: string;
}

/**
 * Time in the run's period that the run leaves out: entries still running and
 * entries of weeks not yet approved, per person.
 */
function openTime(
  ctx: BlockSqlContext,
  time: BlockSqlContext,
  zone: string,
): string {
  const e = (column: string): string => time.col("entries", column);
  const r = (column: string): string => ctx.col("runs", column);
  const employee = byEmployee(time);
  const ended = entryEnded(time, "x");
  const owner = employee ? e("employee") : e("user");
  const employeeSql = employee ? `x.${e("employee")}` : "null::uuid";

  return `
  select case when ${ended} is null then 'running_time' else 'unapproved_time' end as source,
    x.${e("user")} as user_id, ${employeeSql} as employee_id, count(*)::integer as items
  from ${time.table("entries")} x
  where x.${e("tenant")} = v_run.${r("tenant")}
    and ${entryLive(time, "x")}
    and (x.${e("startedAt")} at time zone ${sqlString(zone)})::date between v_run.${r("periodFrom")} and v_run.${r("periodTo")}
    and (${ended} is null or not ${time.fn("time_week_approved")}(x.${e("tenant")}, x.${owner}, x.${e("startedAt")}))
  group by 1, 2, 3`;
}

/** Leave in the run's period that nobody approved, cancelled or rejected yet. */
function openLeave(ctx: BlockSqlContext, leave: BlockSqlContext): string {
  const q = (column: string): string => leave.col("requests", column);
  const r = (column: string): string => ctx.col("runs", column);
  const user = leave.has("requests", "user") ? `q.${q("user")}` : "null::uuid";

  const employee = leaveByEmployee(leave) ? `q.${q("employee")}` : "null::uuid";

  const rejected = leave.has("requests", "rejectedAt")
    ? ` and q.${q("rejectedAt")} is null`
    : "";

  return `
  select 'pending_leave', ${user}, ${employee}, count(*)::integer
  from ${leave.table("requests")} q
  where q.${q("tenant")} = v_run.${r("tenant")}
    and q.${q("approvedAt")} is null and q.${q("cancelledAt")} is null${rejected}
    and q.${q("startsOn")} <= v_run.${r("periodTo")} and q.${q("endsOn")} >= v_run.${r("periodFrom")}
  group by 2, 3`;
}

/**
 * The body of `check_payroll_run_input`: every source item in the run's period
 * that the run leaves out, grouped per person, as `[{ source, userId,
 * employeeId, count }]`. An empty list means the run holds all the time and
 * leave of its period.
 */
export function openItemsSql(
  ctx: BlockSqlContext,
  sources: PayrollCheckSources,
): string {
  const parts = [
    sources.time ? openTime(ctx, sources.time, sources.zone) : "",
    sources.leave ? openLeave(ctx, sources.leave) : "",
  ].filter(Boolean);

  if (parts.length === 0) {
    return "'[]'::jsonb";
  }

  return `coalesce((
    select jsonb_agg(jsonb_build_object('source', o.source, 'userId', o.user_id, 'employeeId', o.employee_id, 'count', o.items)
      order by o.source, coalesce(o.employee_id, o.user_id))
    from (${parts.join("\n  union all")}
    ) o(source, user_id, employee_id, items)
  ), '[]'::jsonb)`;
}
