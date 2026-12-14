import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { readyForPayroll, tablet } from "../src/kiosk.ts";

describe("kiosk", () => {
  it("clocks in and then out", () => {
    expect(tablet("u", "kiosk/u.jpg", false).action).toBe("clock_in");
    expect(tablet("u", "kiosk/u.jpg", true).action).toBe("clock_out");
  });

  it("is not ready while somebody is still clocked in", () => {
    expect(
      readyForPayroll([{ userId: "u", clockIn: "2026-04-13T08:00:00Z" }]),
    ).toBe(false);
  });
});
