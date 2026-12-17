import type { BlockSqlContext } from "../context.ts";

/** How a rental bills: once when it closes, or every day, week or month. */
export const BILLING_INTERVALS = ["on_close", "day", "week", "month"] as const;

/**
 * `options.timeZone`: the IANA zone a rental's days, weeks, months and seasons
 * are counted in. Default `UTC`.
 */
export function rentalTimeZone(ctx: BlockSqlContext): string {
  const zone = ctx.text("timeZone", "UTC");

  try {
    Intl.DateTimeFormat("en", { timeZone: zone });
  } catch {
    throw new TypeError(
      `blocks.rentals.options.timeZone: "${zone}" is not an IANA time zone`,
    );
  }

  return zone;
}

/**
 * How many units a period takes: started hours of elapsed time, started days,
 * weeks and calendar months on the wall clock of `zone`, or for nights the
 * nights slept (a 15:00 check-in and an 11:00 check-out the next day is one
 * night). On the wall clock a day across a daylight saving change is still one
 * day, so Friday 10:00 to Monday 10:00 is 3 days, not 4.
 */
export const unitsFor = (
  unit: string,
  from: string,
  to: string,
  zone: string,
): string => {
  const start = `(${from} at time zone ${zone})`;
  const end = `(${to} at time zone ${zone})`;
  const wall = `extract(epoch from (${end} - ${start}))`;
  const months = `(extract(year from age(${end}, ${start})) * 12 + extract(month from age(${end}, ${start})))::integer`;

  return `(case ${unit}
    when 'hour' then greatest(1, ceil(extract(epoch from (${to} - ${from})) / 3600.0))
    when 'night' then greatest(1, round(${wall} / 86400.0))
    when 'week' then greatest(1, ceil(${wall} / 604800.0))
    when 'month' then greatest(1, ${months} + (case when ${start} + make_interval(months => ${months}) < ${end} then 1 else 0 end))
    else greatest(1, ceil(${wall} / 86400.0)) end)::integer`;
};

/** The memo key of each ledger transaction kind a rental posts. */
export const RENTAL_MEMO = {
  "rental.charge": "memo_key => 'rental.charge'",
  "rental.deposit": "memo_key => 'rental.deposit'",
  "rental.deposit_applied": "memo_key => 'rental.deposit_applied'",
  "rental.deposit_refund": "memo_key => 'rental.deposit_refund'",
} as const;
