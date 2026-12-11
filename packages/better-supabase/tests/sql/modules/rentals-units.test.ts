import { describe, expect, it } from "vitest";

import { sqlString } from "../../../src/core/template.ts";
import {
  rentalTimeZone,
  unitsFor,
} from "../../../src/sql/modules/rentals-units.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const LAYOUT = { migrations: ["select 1;"] };
const db = liteLayouts([LAYOUT]);

/**
 * Raises unless the units of `unit` from `from` to `to` in `zone` are
 * `expected`.
 */
const expectUnits = (
  unit: string,
  from: string,
  to: string,
  zone: string,
  expected: number,
): Promise<void> =>
  db.run(
    LAYOUT,
    `do $$
declare
  v_units integer := ${unitsFor(sqlString(unit), `${sqlString(from)}::timestamptz`, `${sqlString(to)}::timestamptz`, sqlString(zone))};
begin
  if v_units <> ${expected} then
    raise exception '${unit} from ${from} to ${to}: % units, not ${expected}', v_units;
  end if;
end;
$$;`,
  );

describe("rental units", { timeout: 60_000 }, () => {
  it("bills three days across a daylight saving change", async () => {
    // Europe/Amsterdam moves to summer time on 2026-03-29: 71 hours.
    await expectUnits(
      "day",
      "2026-03-27T10:00:00+01:00",
      "2026-03-30T10:00:00+02:00",
      "Europe/Amsterdam",
      3,
    );
    // And back on 2026-10-25: 73 hours.
    await expectUnits(
      "day",
      "2026-10-23T10:00:00+02:00",
      "2026-10-26T10:00:00+01:00",
      "Europe/Amsterdam",
      3,
    );
    await expectUnits(
      "day",
      "2026-10-23T10:00:00+02:00",
      "2026-10-26T10:00:00+01:00",
      "UTC",
      4,
    );
  });

  it("counts calendar months, started hours and nights", async () => {
    await expectUnits(
      "month",
      "2026-01-31T09:00:00Z",
      "2026-02-28T09:00:00Z",
      "UTC",
      1,
    );
    await expectUnits(
      "month",
      "2026-01-15T09:00:00Z",
      "2026-03-15T09:00:01Z",
      "UTC",
      3,
    );
    await expectUnits(
      "hour",
      "2026-03-29T01:30:00+01:00",
      "2026-03-29T03:30:00+02:00",
      "Europe/Amsterdam",
      1,
    );
    await expectUnits(
      "night",
      "2026-03-28T15:00:00+01:00",
      "2026-03-29T11:00:00+02:00",
      "Europe/Amsterdam",
      1,
    );
    await expectUnits(
      "week",
      "2026-03-23T10:00:00+01:00",
      "2026-03-30T10:00:00+02:00",
      "Europe/Amsterdam",
      1,
    );
  });

  it("refuses a time zone that is not one", () => {
    expect(() =>
      rentalTimeZone({ text: () => "Mars/Olympus" } as unknown as Parameters<
        typeof rentalTimeZone
      >[0]),
    ).toThrow(/not an IANA time zone/);
  });
});
