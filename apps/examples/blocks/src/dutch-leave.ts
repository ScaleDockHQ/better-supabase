import {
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
