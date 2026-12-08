import { describe, expect, it } from "vitest";

import { safeRedirectPath } from "../../src/auth/safe-redirect.ts";

describe("safeRedirectPath", () => {
  it.each([
    ["/dashboard?tab=1", "/dashboard?tab=1"],
    ["//evil.test", "/"],
    ["/\\evil.test", "/"],
    ["https://evil.test", "/"],
    ["/\tjavascript:alert(1)", "/"],
    ["", "/"],
    [null, "/"],
    [undefined, "/"],
  ])("maps %j to %j", (next, expected) => {
    expect(safeRedirectPath(next, "/")).toBe(expected);
  });
});
