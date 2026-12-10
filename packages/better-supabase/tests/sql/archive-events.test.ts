import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/render.ts";

/**
 * Every archive and restore records `<entity>.archived` and `<entity>.restored`
 * once, and an archive or restore that changes nothing records nothing (ADR
 * 1293).
 */

function body(module: string, fn: string): string {
  const sql = renderBlocks(["outbox", "audit", module])
    .map((file) => file.contents)
    .join("\n");

  const start = sql.indexOf(
    `create or replace function "better_supabase"."${fn}"`,
  );

  expect(start, `${module}.${fn}`).toBeGreaterThan(-1);

  return sql.slice(start, sql.indexOf("\n$$;", start));
}

const PAIRS = [
  ["shifts", "archive_shift_template", "shift_template.archived"],
  ["shifts", "restore_shift_template", "shift_template.restored"],
  ["medications", "archive_medication", "medication.archived"],
  ["medications", "restore_medication", "medication.restored"],
  ["compliance", "archive_compliance_policy", "compliance_policy.archived"],
  ["compliance", "restore_compliance_policy", "compliance_policy.restored"],
  ["accounting", "archive_accounting_account", "accounting_account.archived"],
  ["accounting", "archive_accounting_account", "accounting_account.restored"],
] as const;

describe("archive and restore events", () => {
  it.each(PAIRS)("%s.%s records %s", (module, fn, type) => {
    expect(body(module, fn)).toContain(`'${type}'`);
  });

  it("records an initiative purge next to the old delete event", () => {
    expect(body("projects", "purge_initiative")).toContain(
      "'initiative.purged'",
    );
    expect(body("projects", "purge_initiative")).not.toContain(
      "'initiative.deleted'",
    );

    const alias = body("projects", "remove_initiative");

    expect(alias).toContain("'initiative.purged'");
    expect(alias).toContain("'initiative.deleted'");
  });

  it("records a deal and task purge, and both events from the aliases", () => {
    expect(body("deals", "purge_deal")).not.toContain("'deal.deleted'");
    expect(body("deals", "delete_deal")).toContain("'deal.deleted'");
    expect(body("deals", "delete_deal")).toContain("'deal.purged'");
    expect(body("tasks", "purge_tasks")).not.toContain("'task.deleted'");
    expect(body("tasks", "delete_task")).toContain("'task.deleted'");
    expect(body("tasks", "delete_task")).toContain("'task.purged'");
  });
});
