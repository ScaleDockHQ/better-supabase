import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { codeStep, columnCheck, timeZoneFunction } from "../codes.ts";

/** The function the schedules' time zone check calls. */
export const TIME_ZONE_FUNCTION = "is_workflow_time_zone";

const isTimeZone =
  (ctx: BlockSqlContext) =>
  (column: string): string =>
    `${ctx.fn(TIME_ZONE_FUNCTION)}(${column})`;

/**
 * A schedule's time zone is an IANA name Postgres knows, such as
 * `Europe/Amsterdam`, checked through a stable function because a check can't
 * read `pg_timezone_names` itself.
 */
export function scheduleTimeZoneSql(ctx: BlockSqlContext): string {
  const check = columnCheck(
    ctx,
    "schedules",
    "timezone",
    "bsb_workflow_schedules_time_zone",
    isTimeZone(ctx),
  );

  return check === ""
    ? ""
    : `\n${timeZoneFunction(ctx.fn(TIME_ZONE_FUNCTION))}\n${check}`;
}

/**
 * Version 4 to 5: trims stored time zones and adds the check `not valid` when
 * one is still unknown, so the schedule keeps running and new writes are
 * checked.
 */
export const scheduleTimeZoneUpgrade: BlockSqlUpgrade = {
  from: 4,
  description:
    "Checks that a workflow schedule's time zone is an IANA name Postgres knows",
  sql: (ctx) => {
    const step = codeStep(ctx, {
      table: "schedules",
      column: "timezone",
      name: "bsb_workflow_schedules_time_zone",
      nullable: false,
      normalize: (column) => `trim(${column})`,
      check: isTimeZone(ctx),
    });

    return step === ""
      ? ""
      : `${timeZoneFunction(ctx.fn(TIME_ZONE_FUNCTION))}\n${step}`;
  },
};
