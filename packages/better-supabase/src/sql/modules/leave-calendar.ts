import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import {
  leaveEndPart,
  leaveHiddenType,
  leavePartial,
  leaveRequestUser,
  leaveStartPart,
} from "./leave-feed.ts";
import {
  leaveByEmployee,
  leaveConfidential,
  leaveConfidentialReader,
} from "./leave-owner.ts";

export const LEAVE_CALENDAR_DAYS = 400;

const LEAVE_CALENDAR_ROWS = 2000;

export function leaveCalendarAccess(
  ctx: BlockSqlContext,
  tenant: string,
  read: string,
): string {
  const calendar = ctx.namedKey("calendar");

  return `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, read)}${calendar === undefined ? "" : ` or ${ctx.can("tenant", tenant, sqlString(calendar))}`})`;
}

export function leaveCalendar(
  ctx: BlockSqlContext,
  read: string,
  mineRow: (row: string) => string,
): string {
  const fn = ctx.fn("leave_calendar");
  const q = (column: string): string => `r.${ctx.col("requests", column)}`;
  const ty = (column: string): string => `t.${ctx.col("types", column)}`;
  const confidential = leaveConfidential(ctx);

  const masked = [
    leaveHiddenType(ctx, "t"),
    ...(confidential
      ? [
          `(${ty("confidential")} and not v_confidential and not coalesce(${mineRow("r")}, false))`,
        ]
      : []),
  ].join(" or ");

  const shown = (value: string): string =>
    `case when ${masked} then null else ${value} end`;

  return `
create or replace function ${fn}(tenant ${ctx.idType}, starts date, ends date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_confidential boolean := ${confidential ? leaveConfidentialReader(ctx, "leave_calendar.tenant") : "true"};
  v_rows jsonb;
begin
  if not ${leaveCalendarAccess(ctx, "leave_calendar.tenant", read)} then
    ${fail("LEAVE_FORBIDDEN", "not allowed to read the leave calendar")}
  end if;
  if leave_calendar.starts is null or leave_calendar.ends is null or leave_calendar.ends < leave_calendar.starts or leave_calendar.ends - leave_calendar.starts > ${String(LEAVE_CALENDAR_DAYS)} then
    ${fail("LEAVE_CALENDAR_RANGE", `the leave calendar needs a range of at most ${String(LEAVE_CALENDAR_DAYS)} days`, "22023")}
  end if;
  select coalesce(jsonb_agg(z.item order by z.starts_on, z.id), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object('id', ${q("id")}, 'userId', ${leaveRequestUser(ctx, "r")}${leaveByEmployee(ctx) ? `, 'employeeId', ${q("employee")}` : ""},
      'typeId', ${shown(`${q("type")}::text`)}, 'type', ${shown(ty("name"))}${ctx.has("types", "color") ? `, 'color', ${shown(ty("color"))}` : ""},
      'startsOn', ${q("startsOn")}, 'endsOn', ${q("endsOn")}, 'partial', ${leavePartial(ctx, "r")}, 'startPart', ${leaveStartPart(ctx, "r")}, 'endPart', ${leaveEndPart(ctx, "r")}) as item,
      ${q("startsOn")} as starts_on, ${q("id")} as id
    from ${ctx.table("requests")} r
    join ${ctx.table("types")} t on ${ty("id")} = ${q("type")}
    where ${q("tenant")} = leave_calendar.tenant and ${q("approvedAt")} is not null and ${q("cancelledAt")} is null
      and ${q("endsOn")} >= leave_calendar.starts and ${q("startsOn")} <= leave_calendar.ends
    order by ${q("startsOn")}, ${q("id")}
    limit ${String(LEAVE_CALENDAR_ROWS)}
  ) z;
  return v_rows;
end;
$$;
${userGrant(`${fn}(${ctx.idType}, date, date)`)}
`;
}
