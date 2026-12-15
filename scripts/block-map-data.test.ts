import { describe, expect, it } from "vitest";

import type { BlockEntry, BlockMap, ProveReport } from "./block-map-data.ts";

import {
  blocksTouchedBy,
  closestNames,
  findBlock,
  formatBlockMap,
  formatSummary,
  parseBlockMap,
  ROOTS,
  staleFixtureEntries,
} from "./block-map-data.ts";
import {
  goldenFilter,
  stepFiles,
  tapCounts,
  vitestCounts,
} from "./block-prove.ts";

const entry = (name: string, extra: Partial<BlockEntry> = {}): BlockEntry => ({
  name,
  block: null,
  modules: [name],
  sources: [`sql/modules/${name}.ts`, `blocks/${name}/`],
  golden: [`tests/sql/__golden__/${name}.sql`],
  unit: [`tests/sql/modules/${name}.test.ts`],
  pgtap: [],
  integration: [],
  docs: null,
  examples: [],
  ...extra,
});

const MAP: BlockMap = {
  about: "test",
  roots: ROOTS,
  counts: {
    entries: 3,
    withGolden: 3,
    withPgtap: 1,
    withoutPgtap: 2,
    withIntegration: 1,
    withoutIntegration: 2,
    unownedUnit: 0,
    unownedPgtap: 0,
    unownedIntegration: 0,
  },
  blocks: [
    entry("outbox", {
      pgtap: ["outbox_xid_stamp.test.sql"],
      integration: ["tests/integration/outbox.integration.test.ts"],
    }),
    entry("queue"),
    entry("tasks"),
  ],
};

describe("the block map", () => {
  it("reads back what it writes, one entry per line", () => {
    const text = formatBlockMap(MAP);

    expect(parseBlockMap(text)).toEqual(MAP);
    expect(
      text.split("\n").filter((line) => line.includes('"name"')),
    ).toHaveLength(3);
  });

  it("rejects a file that is not a map", () => {
    expect(() => parseBlockMap('{"blocks": 1}')).toThrow(
      /pnpm regen block-map/,
    );
  });

  it("finds a block by name, and suggests the closest names otherwise", () => {
    expect(findBlock(MAP, "queue")).toEqual({
      found: true,
      entry: MAP.blocks[1],
    });
    expect(findBlock(MAP, "outbx")).toEqual({
      found: false,
      closest: ["outbox"],
    });
    expect(closestNames(MAP, "task")).toEqual(["tasks"]);
    expect(closestNames(MAP, "zzzzzzzzzz")).toEqual([]);
  });

  it("selects the blocks whose files changed, and names shared block code", () => {
    const selection = blocksTouchedBy(MAP, [
      "packages/better-supabase/src/blocks/outbox/index.ts",
      "supabase/tests/database/outbox_xid_stamp.test.sql",
      "packages/better-supabase/tests/sql/modules/tasks.test.ts",
      "packages/better-supabase/src/sql/shared.ts",
      "README.md",
    ]);

    expect(selection.entries.map((each) => each.name)).toEqual([
      "outbox",
      "tasks",
    ]);
    expect(selection.shared).toEqual([
      "packages/better-supabase/src/sql/shared.ts",
    ]);
  });

  it("does not take a folder for the files that share its prefix", () => {
    const selection = blocksTouchedBy(MAP, [
      "packages/better-supabase/src/blocks/outbox-extra/index.ts",
    ]);

    expect(selection.entries).toEqual([]);
  });

  it("lists each step's files from the repo root", () => {
    const outbox = MAP.blocks.slice(0, 1);

    expect(stepFiles(outbox, "pgtap")).toEqual([
      "supabase/tests/database/outbox_xid_stamp.test.sql",
    ]);
    expect(stepFiles(MAP.blocks, "golden")).toHaveLength(3);
  });

  it("filters the golden tests to the named modules only", () => {
    const filter = new RegExp(goldenFilter(["ai", "outbox"]));

    expect(
      filter.test("SQL module output > outbox renders the golden SQL"),
    ).toBe(true);
    expect(
      filter.test("SQL module output > ai stamps every file with the hash"),
    ).toBe(true);
    expect(
      filter.test("SQL module output > ai-cache renders the golden SQL"),
    ).toBe(false);
  });

  it("reads the counts of Vitest and pg_prove", () => {
    expect(
      vitestCounts(
        '{"numPassedTests":4,"numFailedTests":1,"numPendingTests":2}',
      ),
    ).toEqual({ passed: 4, failed: 1, skipped: 2 });
    expect(vitestCounts("not json")).toBeUndefined();
    expect(
      tapCounts(
        "t1.sql .. Failed 2/5 subtests\nt2.sql .. ok\nFiles=2, Tests=9, 1 wallclock secs\nResult: FAIL",
      ),
    ).toEqual({ passed: 7, failed: 2, skipped: 0 });
  });

  it("summarizes what ran and what was not produced", () => {
    const report: ProveReport = {
      blocks: ["outbox"],
      ok: true,
      seconds: 12.34,
      steps: [
        {
          kind: "unit",
          status: "passed",
          files: 2,
          passed: 40,
          failed: 0,
          skipped: 0,
          seconds: 5,
          command: "vitest",
        },
        {
          kind: "golden",
          status: "passed",
          files: 1,
          passed: 3,
          failed: 0,
          skipped: 0,
          seconds: 7,
          command: "vitest",
        },
        {
          kind: "pgtap",
          status: "not-run",
          files: 1,
          passed: 0,
          failed: 0,
          skipped: 0,
          seconds: 0,
          command: null,
          note: "--no-db was passed",
        },
        {
          kind: "integration",
          status: "none",
          files: 0,
          passed: 0,
          failed: 0,
          skipped: 0,
          seconds: 0,
          command: null,
        },
      ],
    };

    expect(formatSummary(report)).toBe(
      [
        "block:prove outbox: passed, 2 steps ran in 12.3 s",
        "- unit: passed, 2 files, 40 passed, 0 failed (5.0 s)",
        "- golden: passed, 1 file, 3 passed, 0 failed (7.0 s)",
        "- pgtap: NOT PRODUCED (1 file; --no-db was passed)",
        "- integration: none exists for this block",
      ].join("\n"),
    );
  });

  it("names the blocks whose changed SQL the fixture does not install yet", () => {
    const emitter = "packages/better-supabase/src/sql/modules/outbox.ts";

    expect(staleFixtureEntries(MAP.blocks, [emitter])).toEqual(["outbox"]);
    expect(
      staleFixtureEntries(MAP.blocks, [
        emitter,
        "supabase/schemas/_better_supabase/900_better_supabase_023_outbox.sql",
      ]),
    ).toEqual([]);
    expect(
      staleFixtureEntries(MAP.blocks, [
        "packages/better-supabase/src/blocks/outbox/index.ts",
      ]),
    ).toEqual([]);
  });
});
