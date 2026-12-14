import {
  allowanceRule,
  settleAllowances,
} from "better-supabase/blocks/time-rules";

/** Holiday and Sunday allowances before the evening one. */
export const allowanceRules = [
  allowanceRule({
    name: "Holiday",
    hourType: "holiday",
    percent: 100,
    publicHoliday: true,
  }),
  allowanceRule({
    name: "Sunday",
    hourType: "sunday",
    percent: 50,
    weekdays: [7],
  }),
  allowanceRule({
    name: "Evening",
    hourType: "evening",
    percent: 25,
    from: "20:00",
    to: "24:00",
  }),
];

/** Sunday hours become time off, the rest is paid on the payslip. */
export function settleMonth(
  totals: Parameters<typeof settleAllowances>[0]["totals"],
  hourlyRates: Record<string, number>,
) {
  return settleAllowances({
    totals,
    settlement: { sunday: "time_for_time" },
    hourlyRates,
  });
}
