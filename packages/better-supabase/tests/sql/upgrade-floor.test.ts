import { describe, expect, it } from "vitest";

import type { BlockSql } from "../../src/sql/module-types.ts";

import { blockSqlVersion } from "../../src/sql/module-types.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import {
  UPGRADE_FLOOR_RELEASE,
  UPGRADE_FLOOR_VERSIONS,
  UpgradeFloorError,
  upgradeFloor,
} from "../../src/sql/upgrade-floor.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";

describe("UPGRADE_FLOOR_VERSIONS", () => {
  it("is the 0.95.0 release", () => {
    expect(UPGRADE_FLOOR_RELEASE).toBe("0.95.0");
  });

  it("lists registered modules above version 1, never above their current version", () => {
    const wrong = Object.entries(UPGRADE_FLOOR_VERSIONS).filter(
      ([name, floor]) => {
        const module = SQL_MODULES[name];

        return (
          module === undefined || floor <= 1 || floor > blockSqlVersion(module)
        );
      },
    );

    expect(wrong).toEqual([]);
  });

  it("defaults a module the floor release did not list to version 1", () => {
    expect(upgradeFloor("tasks")).toBe(UPGRADE_FLOOR_VERSIONS["tasks"]);
    expect(upgradeFloor("not-a-module")).toBe(1);
  });
});

describe("upgradePlan below the floor", () => {
  const floor = upgradeFloor("audit");

  it("throws one error naming every module below its floor and the release to upgrade with", () => {
    let error: unknown;

    try {
      upgradePlan([
        { module: "audit", version: floor - 1 },
        { module: "queue", version: 1 },
        { module: "attachments", version: 2 },
      ]);
    } catch (error_) {
      error = error_;
    }

    if (!(error instanceof UpgradeFloorError)) {
      throw new TypeError("expected an UpgradeFloorError");
    }

    expect(error.code).toBe("below_upgrade_floor");
    expect(error.modules).toEqual([
      { module: "audit", version: floor - 1, floor },
      { module: "queue", version: 1, floor: upgradeFloor("queue") },
      { module: "attachments", version: 2, floor: upgradeFloor("attachments") },
    ]);
    expect(error.message).toContain(
      `audit is at version ${String(floor - 1)}, below version ${String(floor)} of better-supabase 0.95`,
    );
    expect(error.message).toContain("Upgrades start at better-supabase 0.95.");
    expect(error.message).toContain("`npx better-supabase@0.95 upgrade`");
  });

  it("checks a renamed instance against its block's floor", () => {
    expect(() =>
      upgradePlan([{ module: "maintenance", block: "tasks", version: 1 }]),
    ).toThrow(UpgradeFloorError);
  });

  it("leaves a custom-mode module alone", () => {
    expect(
      upgradePlan([{ module: "teams", version: 1 }], {
        modules: { teams: { mode: "custom" } },
      }),
    ).toEqual([]);
  });

  it("plans the steps a later release adds from the floor", () => {
    const audit = SQL_MODULES["audit"]!;

    const later: BlockSql = {
      ...audit,
      version: floor + 1,
      upgrades: [
        { from: floor, description: "A later step.", sql: () => "select 1;" },
      ],
    };

    expect(
      upgradePlan(
        [{ module: "audit", version: floor }],
        {},
        { ...SQL_MODULES, audit: later },
      ),
    ).toEqual([
      {
        module: "audit",
        from: floor,
        to: floor + 1,
        steps: [
          {
            from: floor,
            description: "A later step.",
            sql: "select 1;",
            adopted: [],
          },
        ],
      },
    ]);
  });
});
