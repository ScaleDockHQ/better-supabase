import { describe, expect, it } from "vitest";

import { renderBlocks } from "../app-columns.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (modules: readonly string[], layout: Layout = {}): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "calendar")
    .map((file) => file.contents)
    .join("\n");

const withHours = (workingHours: Record<string, unknown>): Layout => ({
  modules: { calendar: { options: { workingHours } } },
});

describe("calendar working hours options", () => {
  it("renders no employee, rota or default schedule by default", () => {
    const sql = sqlOf(["employees", "calendar"]);

    expect(sql).not.toContain('"employee_id" uuid not null');
    expect(sql).not.toContain('"cycle_week"');
    expect(sql).not.toContain("calendar_default_hours");
  });

  it("keys hours by employee, by rota week and adds the default week", () => {
    const sql = sqlOf(
      ["employees", "calendar"],
      withHours({
        owner: "employee",
        cycleWeeks: 2,
        cycleAnchor: "2030-03-04",
        defaults: true,
      }),
    );

    expect(sql).toContain('"employee_id" uuid not null');
    expect(sql).toContain('"cycle_week" smallint not null default 1');
    expect(sql).toContain("date '2030-03-04'");
    expect(sql).toContain("set_calendar_default_hours");
    expect(sql).toContain("get_calendar_default_hours");
    expect(sql).toContain("employee_id uuid default null");
  });

  it("refuses options it can't render", () => {
    expect(() => sqlOf(["calendar"], withHours({ owner: "employee" }))).toThrow(
      "employees",
    );
    expect(() => sqlOf(["calendar"], withHours({ cycleWeeks: 5 }))).toThrow(
      "cycleWeeks takes 1 to 4",
    );
    expect(() =>
      sqlOf(["calendar"], withHours({ cycleAnchor: "2030-03-05" })),
    ).toThrow("cycleAnchor takes a Monday");
  });
});
