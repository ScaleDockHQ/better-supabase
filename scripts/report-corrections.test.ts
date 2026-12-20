import { describe, expect, it } from "vitest";

import { groupCorrections, parseFixLog } from "./report-corrections.ts";

describe("report-corrections", () => {
  it("groups fix commits by scope and flags repeat causes", () => {
    const log = [
      "abc1234\t2026-12-18\tfix(doctor): catch return-then-forbidden",
      "def5678\t2026-12-19\tfeat(sql): add builders",
      "ghi9012\t2026-12-19\tfix(doctor): handle schema-qualified target",
      "jkl3456\t2026-12-20\tfix(next): evict stale tag on sign-out",
      "mno7890\t2026-12-20\tfix: trim trailing space",
    ].join("\n");

    const entries = parseFixLog(log);
    const groups = groupCorrections(entries);

    expect(entries).toHaveLength(4);
    expect(
      groups.map((group) => [group.scope, group.count, group.repeatCandidate]),
    ).toEqual([
      ["doctor", 2, true],
      ["next", 1, false],
      ["unscoped", 1, false],
    ]);
  });
});
