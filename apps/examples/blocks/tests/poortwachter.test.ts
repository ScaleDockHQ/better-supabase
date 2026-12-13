import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { gatekeeperTasks } from "../src/poortwachter.ts";

describe("gatekeeperTasks", () => {
  it("moves the deadlines by the healthy days of a relapse", () => {
    const tasks = gatekeeperTasks(
      [
        { startedOn: "2026-01-05", returnedOn: "2026-01-19" },
        { startedOn: "2026-02-02" },
      ],
      "2026-02-03",
    );

    expect(tasks[0]?.dueOn.toString()).toBe("2026-03-01");
    expect(tasks.map((task) => task.key)).toContain("wia_application");
  });

  it("creates nothing once the case closed", () => {
    expect(
      gatekeeperTasks(
        [{ startedOn: "2026-01-05", returnedOn: "2026-01-19" }],
        "2026-03-01",
      ),
    ).toEqual([]);
  });
});
