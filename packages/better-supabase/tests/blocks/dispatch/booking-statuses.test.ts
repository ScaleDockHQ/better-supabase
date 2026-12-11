import { describe, expect, it } from "vitest";

import { workOrderProgress } from "../../../src/blocks/dispatch/index.ts";

describe("workOrderProgress", () => {
  it("is unscheduled without a live booking", () => {
    expect(workOrderProgress([])).toBe("unscheduled");
    expect(workOrderProgress([{ status: "cancelled" }])).toBe("unscheduled");
  });

  it("is scheduled while visits are only booked", () => {
    expect(
      workOrderProgress([{ status: "scheduled" }, { status: "cancelled" }]),
    ).toBe("scheduled");
  });

  it("is in progress once a visit has started", () => {
    expect(workOrderProgress([{ status: "en_route" }])).toBe("in_progress");
    expect(
      workOrderProgress([{ status: "on_site" }, { status: "scheduled" }]),
    ).toBe("in_progress");
  });

  it("reads in progress with one completed and one scheduled booking", () => {
    expect(
      workOrderProgress([{ status: "completed" }, { status: "scheduled" }]),
    ).toBe("in_progress");
  });

  it("is completed when every live booking is completed", () => {
    expect(
      workOrderProgress([{ status: "completed" }, { status: "cancelled" }]),
    ).toBe("completed");
  });

  it("is completed when a visit finished the job, whatever else is booked", () => {
    expect(
      workOrderProgress([
        { status: "completed", completesWorkOrder: true },
        { status: "scheduled" },
      ]),
    ).toBe("completed");
  });
});
