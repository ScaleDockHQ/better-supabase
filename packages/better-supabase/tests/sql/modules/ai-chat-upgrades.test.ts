import { describe, expect, it } from "vitest";

import { moduleContext } from "../../../src/sql/module-context.ts";
import { aiChatUpgradeFrom7 } from "../../../src/sql/modules/ai-chat-upgrades.ts";
import { SQL_MODULES } from "../../../src/sql/registry.ts";

const NAMES = ["memberships", "permissions", "streams", "ai-chat"];

describe("ai-chat upgrade from 7", () => {
  it("is the module's upgrade step from version 7", () => {
    expect(SQL_MODULES["ai-chat"]?.version).toBe(10);
    expect(
      SQL_MODULES["ai-chat"]?.upgrades?.some((step) => step.from === 7),
    ).toBe(true);
  });

  it("has a step from 9 for the claim and the approval continuation", () => {
    const step = SQL_MODULES["ai-chat"]?.upgrades?.find(
      (upgrade) => upgrade.from === 9,
    );

    expect(step?.description).toContain("decide_ai_tool_approvals");
    expect(step?.description).toContain("displaced");
    expect(step?.sql(moduleContext("ai-chat", {}, NAMES))).toBe("");
  });

  it("adds the new columns of the tables the module owns", () => {
    const sql = aiChatUpgradeFrom7(moduleContext("ai-chat", {}, NAMES));

    expect(sql).toContain(
      'alter table "better_supabase"."ai_runs" add column if not exists "parent_run_id" uuid;',
    );
    expect(sql).toContain('add column if not exists "contact_id" uuid;');
    expect(sql).toContain(
      'drop function if exists "better_supabase"."set_ai_run_cost"(text, bigint, jsonb);',
    );
  });

  it("skips a column the app maps to null and a table the app owns", () => {
    const sql = aiChatUpgradeFrom7(
      moduleContext(
        "ai-chat",
        {
          ownTables: { "app.runs": "app.sql" },
          modules: {
            "ai-chat": {
              tables: { runs: "app.runs" },
              columns: { participants: { contact: null } },
            },
          },
        },
        NAMES,
      ),
    );

    expect(sql).not.toContain("contact_id");
    expect(sql).not.toContain("parent_run_id");
    expect(sql).toContain('"subject_type" text;');
  });
});
