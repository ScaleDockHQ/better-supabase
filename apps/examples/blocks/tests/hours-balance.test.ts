import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { weekDashboard } from "../src/hours-balance.ts";

const days = (minutes: number) =>
  ["06", "07", "08", "09", "10"].map((d) => ({ on: `2026-04-${d}`, minutes }));

describe("weekDashboard", () => {
  it("lists plus and minus contracts", () => {
    const summary = weekDashboard({ ann: days(600), bob: days(300) });

    expect(summary.rows.map((r) => [r.contractId, r.balance])).toEqual([
      ["ann", 600],
      ["bob", -900],
    ]);
    expect(summary.outsideThreshold).toEqual(["bob"]);
  });
});
