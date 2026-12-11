import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const BASE = [
  "memberships",
  "permissions",
  "subjects",
  "ledger",
  "numbering",
  "catalog",
  "assets",
  "approvals",
  "accounting",
];

const accountingSql = (layout: Layout = {}): string =>
  renderBlocks(BASE, layout)
    .filter((file) => file.module === "accounting")
    .map((file) => file.contents)
    .join("\n");

const body = (sql: string, fn: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${fn}"`);

  return start === -1 ? "" : sql.slice(start, sql.indexOf("$$;", start));
};

describe("accounting dimension rules", () => {
  const sql = accountingSql();

  it("renders the rule, default, block and allocation tables", () => {
    for (const table of [
      "accounting_dimension_defaults",
      "accounting_dimension_rules",
      "accounting_dimension_blocks",
      "accounting_allocation_rules",
      "accounting_allocation_targets",
      "accounting_allocation_runs",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
    }

    expect(sql).toContain('unique ("rule_id", "period_id")');
  });

  it("gives dimension values a parent that can't be itself", () => {
    expect(sql).toContain('"parent_value_id"');
    expect(sql).toContain("parent_self_check");
    expect(body(sql, "set_accounting_dimension_value_parent")).toContain(
      "can''t sit under itself or its own descendants",
    );
  });

  it("applies defaults, checks rules and blocked pairs when an entry posts", () => {
    const post = body(sql, "accounting_post");
    const check = body(sql, "accounting_apply_dimension_rules");

    expect(post).toContain("accounting_apply_dimension_rules");
    expect(post).toContain(
      "'fx_revaluation', 'fiscal_year', 'opening_balance', 'allocation'",
    );
    expect(post).toContain("import_run() is not null");
    expect(check).toContain("ACCOUNTING_DIMENSION_REQUIRED");
    expect(check).toContain("ACCOUNTING_DIMENSION_NOT_ALLOWED");
    expect(check).toContain("ACCOUNTING_DIMENSION_BLOCKED");
    expect(check).toContain("'dimension_value'");
    expect(check).toContain('order by z."key", y."priority"');
  });

  it("lets an account rule win over the rule of its type", () => {
    expect(body(sql, "accounting_apply_dimension_rules")).toMatch(
      /o\."scope_kind" = 'account' and o\."scope_key" = ac\."id"::text/,
    );
  });

  it("matches reports against the roll-up expansion of the filter", () => {
    for (const fn of [
      "accounting_trial_balance",
      "accounting_profit_and_loss",
      "accounting_balance_sheet",
      "accounting_column_balance",
      "accounting_budget_vs_actual",
    ]) {
      expect(body(sql, fn)).toContain("accounting_expand_dimension_filter");
    }
  });

  it("runs an allocation once per rule and period and books a balanced entry", () => {
    const run = body(sql, "run_accounting_allocation");

    expect(run).toContain("'alreadyRun', true");
    expect(run).toContain("'allocation'");
    expect(run).toContain("post_accounting_entry");
    expect(run).toContain("floor(v_amount * v_target.weight / v_total_weight)");
    expect(run).toContain("when v_index = v_count then v_left");
  });

  it("falls back to the plain filter when the rule tables are off", () => {
    const off = accountingSql({
      modules: {
        accounting: {
          tables: {
            dimensionDefaults: null,
            dimensionRules: null,
            dimensionBlocks: null,
            allocationRules: null,
            allocationTargets: null,
            allocationRuns: null,
          },
        },
      },
    });

    expect(off).not.toContain("accounting_expand_dimension_filter");
    expect(off).not.toContain("accounting_apply_dimension_rules");
    expect(body(off, "accounting_trial_balance")).toContain("@> coalesce(");
  });
});
