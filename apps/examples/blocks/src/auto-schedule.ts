import { autoSchedule } from "better-supabase/blocks/shifts";

/** A cost-first draft for one open shift; planners publish it themselves. */
export function draftWeek() {
  return autoSchedule({
    strategy: "cost",
    shifts: [
      { id: "mon", start: "2026-04-06T09:00", end: "2026-04-06T17:00" },
      { id: "tue", start: "2026-04-07T09:00", end: "2026-04-07T17:00" },
    ],
    employees: [
      { id: "ann", hourlyCost: 2400 },
      { id: "bob", hourlyCost: 2000, maxMinutesPerWeek: 8 * 60 },
    ],
  });
}
