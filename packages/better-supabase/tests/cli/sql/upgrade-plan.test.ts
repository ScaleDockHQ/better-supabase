import { describe, expect, it } from "vitest";

import { planLines } from "../../../src/cli/sql/upgrade.ts";

const plan = [
  {
    module: "impersonation",
    from: 3,
    to: 4,
    steps: [
      {
        from: 3,
        description: "Support sessions gain kind.",
        sql: "select 1;",
        adopted: ["public.my_sessions"],
      },
    ],
  },
];

describe("upgrade --plan output", () => {
  it("lists each step with the tables of your own it changes", () => {
    const text = planLines(plan, [], ["public.my_sessions"], []);

    expect(text).toContain("impersonation: version 3 to 4");
    expect(text).toContain("changes your own table public.my_sessions");
    expect(text).toContain(
      "Tables of your own that upgrade changes: public.my_sessions.",
    );
    expect(text).toContain("Nothing was written.");
  });

  it("says so when no table of yours changes", () => {
    const text = planLines(
      [{ ...plan[0]!, steps: [{ ...plan[0]!.steps[0]!, adopted: [] }] }],
      [],
      [],
      [],
    );

    expect(text).toContain("No table of your own changes.");
  });

  it("reports an install that is current", () => {
    expect(planLines([], [], [], [])).toContain("current versions");
  });
});
