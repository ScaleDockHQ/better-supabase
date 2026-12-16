import { describe, expect, it } from "vitest";

import { matchesEventType } from "../../src/core/event-pattern.ts";

describe("matchesEventType", () => {
  it.each([
    ["*", "deal.won", true],
    ["deal.won", "deal.won", true],
    ["deal.won", "deal.lost", false],
    ["deal.*", "deal.won", true],
    ["deal.*", "dealer.won", false],
    ["deal.*", "deal", false],
    ["*.status_changed", "deal.status_changed", true],
    ["*.status_changed", "deal.old_status_changed", false],
    ["*.status_changed", "status_changed", false],
  ])("%s on %s is %s", (pattern, type, expected) => {
    expect(matchesEventType(pattern, type)).toBe(expected);
  });
});
