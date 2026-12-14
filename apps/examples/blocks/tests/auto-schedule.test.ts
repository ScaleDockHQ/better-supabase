import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { draftWeek } from "../src/auto-schedule.ts";

describe("draftWeek", () => {
  it("stays a draft and respects the weekly limit", () => {
    const draft = draftWeek();

    expect(draft.status).toBe("draft");
    expect(draft.assignments.map((a) => a.employeeId)).toEqual(["bob", "ann"]);
  });
});
