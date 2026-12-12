import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../app-columns.ts";

const NAMES = ["memberships", "permissions", "streams", "usage", "ai-chat"];

const sqlOf = (
  modules: AnyBlocksConfig = {},
  names: readonly string[] = NAMES,
): string =>
  renderBlocks(names, { modules })
    .filter((file) => file.module === "ai-chat" && file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

describe("ai-chat run metering", () => {
  it("refuses a cost meter that is not a meter name", () => {
    expect(() =>
      sqlOf({ "ai-chat": { options: { costMeter: "Cost In Cents" } } }),
    ).toThrow(
      'blocks.ai-chat.options.costMeter: "Cost In Cents" is not a meter name',
    );
  });

  it("meters the cost on the configured meter, once per run", () => {
    const sql = sqlOf({ "ai-chat": { options: { costMeter: "ai.cents" } } });

    expect(sql).toContain("'ai.cents'");
    expect(sql).toContain("'ai_run:' ||");
    expect(sql).not.toContain('usage_meters"()');
  });

  it("meters only the meters the usage catalog declares", () => {
    const sql = sqlOf({
      usage: { options: { meters: { "ai.cost_micro_usd": {} } } },
    });

    expect(sql).toContain(`"usage_meters"() ? 'ai.cost_micro_usd'`);
  });

  it("meters nothing without the usage block", () => {
    const sql = sqlOf({}, ["memberships", "permissions", "streams", "ai-chat"]);

    expect(sql).toContain("set_ai_run_cost");
    expect(sql).not.toContain("record_usage");
  });

  it("reads the run's tenant from its chat when the runs table has none", () => {
    const sql = sqlOf({ "ai-chat": { columns: { runs: { tenant: null } } } });

    expect(sql).toContain("v_tenant := (select c.");
    expect(sql).not.toContain("A parent run belongs to the run's organization");
  });
});
