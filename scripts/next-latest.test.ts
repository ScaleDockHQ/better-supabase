import { describe, expect, it } from "vitest";

import {
  minimumReleaseAge,
  newestRelease,
  withNextPins,
} from "./next-latest.ts";

const DAY = 24 * 60;
const NOW = Date.parse("2026-12-05T12:00:00Z");

const TIMES = {
  created: "2011-07-10T00:00:00Z",
  modified: "2026-12-05T00:00:00Z",
  "15.5.29": "2026-12-03T00:00:00Z",
  "16.4.6": "2026-11-09T20:33:38Z",
  "16.5.0-rc.6": "2026-12-02T10:41:59Z",
  "16.5.0": "2026-12-02T16:09:24Z",
  "16.5.1": "2026-12-05T06:00:00Z",
  "16.6.0-canary.4": "2026-12-04T23:55:10Z",
  "16.10.0": "2026-12-01T00:00:00Z",
};

describe("newestRelease", () => {
  it("takes the highest stable release that is old enough", () => {
    expect(newestRelease(TIMES, "16.5.1", NOW, DAY)).toBe("16.5.0");
    expect(newestRelease(TIMES, "16.5.1", NOW, 0)).toBe("16.5.1");
  });

  it("compares versions by number and stops at the latest tag", () => {
    expect(newestRelease(TIMES, "16.10.0", NOW, DAY)).toBe("16.10.0");
    expect(newestRelease(TIMES, "16.4.6", NOW, DAY)).toBe("16.4.6");
  });

  it("answers undefined when no release is old enough", () => {
    expect(
      newestRelease({ "17.0.0": "2026-12-05T11:00:00Z" }, "17.0.0", NOW, DAY),
    ).toBeUndefined();
  });
});

describe("withNextPins", () => {
  const yaml = [
    "catalog:",
    "  # The version next depends on.",
    '  "@next/env": 16.4.6',
    '  "@next/playwright": 16.4.6',
    "  next: 16.4.6",
    "  next-intl: 4.16.2",
    "catalogs:",
    "  peers:",
    '    next: ">=16.4.6 <17"',
    "minimumReleaseAge: 1440",
    "",
  ].join("\n");

  it("moves the three catalog pins and nothing else", () => {
    expect(withNextPins(yaml, "16.5.0")).toBe(
      yaml
        .replace('"@next/env": 16.4.6', '"@next/env": 16.5.0')
        .replace('"@next/playwright": 16.4.6', '"@next/playwright": 16.5.0')
        .replace("  next: 16.4.6", "  next: 16.5.0"),
    );
  });

  it("fails when a pin is missing, so a catalog rewrite is noticed", () => {
    expect(() =>
      withNextPins(yaml.replace("  next: 16.4.6\n", ""), "16.5.0"),
    ).toThrow("next");
  });

  it("reads the release age the workspace sets", () => {
    expect(minimumReleaseAge(yaml)).toBe(1440);
    expect(minimumReleaseAge("catalog:\n")).toBe(0);
  });
});
