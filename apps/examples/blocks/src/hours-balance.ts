import {
  hoursBalance,
  summarizeHoursBalances,
} from "better-supabase/blocks/time-entries";

/** A 40-hour contract that carries over at most 40 hours of overtime. */
const contract = (id: string) => ({ id, minutesPerWeek: 40 * 60 });

/** The dashboard line for two employees over one week, in minutes. */
export function weekDashboard(
  worked: Readonly<Record<string, readonly { on: string; minutes: number }[]>>,
) {
  return summarizeHoursBalances(
    Object.entries(worked).map(([id, minutes]) =>
      hoursBalance({
        contract: contract(id),
        period: "week",
        from: "2026-04-06",
        asOf: "2026-04-12",
        worked: minutes,
        carryOver: { maxPlus: 40 * 60 },
      }),
    ),
    { threshold: 10 * 60 },
  );
}
