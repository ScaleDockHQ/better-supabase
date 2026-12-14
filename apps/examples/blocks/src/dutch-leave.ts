import {
  advEntitlement,
  closureLeave,
  leaveBalances,
  proRataEntitlement,
} from "better-supabase/blocks/leave";

const HOUR = 60;

/**
 * The balances of someone who started on 1 July 2026 on a 40-hour week, with
 * 160 statutory and 40 extra-statutory hours a year, in minutes.
 */
export function newStarterBalances(
  taken: readonly { on: string; hours: number }[],
  asOf: string,
) {
  const startOn = "2026-07-01";

  return leaveBalances({
    grants: [
      {
        kind: "statutory",
        year: 2026,
        amount: proRataEntitlement({ yearly: 160 * HOUR, year: 2026, startOn }),
      },
      {
        kind: "extra_statutory",
        year: 2026,
        amount: proRataEntitlement({ yearly: 40 * HOUR, year: 2026, startOn }),
      },
    ],
    taken: taken.map((entry) => ({ on: entry.on, amount: entry.hours * HOUR })),
    asOf,
  });
}

/** A 40-hour employee's ADV days and the winter closure charged to them. */
export function winterClosureBalances() {
  return leaveBalances({
    grants: [
      { kind: "statutory", year: 2026, amount: 160 * HOUR },
      {
        kind: "adv",
        year: 2026,
        amount: advEntitlement({
          contractMinutesPerWeek: 40 * HOUR,
          fullTimeMinutesPerWeek: 40 * HOUR,
          paidMinutesPerWeek: 36 * HOUR,
        }),
      },
    ],
    taken: closureLeave({
      closures: [{ from: "2026-12-24", to: "2027-01-01" }],
      schedule: { 1: 480, 2: 480, 3: 480, 4: 480, 5: 480 },
      holidays: ["2026-12-25", "2026-12-26", "2027-01-01"],
    }),
    asOf: "2026-12-31",
  });
}
