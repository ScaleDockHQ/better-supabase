import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { moduleContext } from "../../src/sql/module-context.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";

/**
 * Tenant tables that declare no `lifecycle` yet, so the data-lifecycle module
 * neither exports nor erases them with the tenant. The list only shrinks: a new
 * tenant table declares its lifecycle, and a table that gains one leaves it.
 */
const UNDECLARED = [
  "queue.schedules",
  "webhook-inbox.messages",
  "permissions.roles",
  "data-lifecycle.exports",
  "data-lifecycle.deletions",
  "data-lifecycle.holds",
  "sso.syncLog",
  "credentials.secrets",
  "calendar.defaultAlarms",
  // Created only with `workingHours.defaults`, and hasTable cannot tell that yet:
  // a lifecycle would make data-lifecycle purge a table that is not there.
  "calendar.defaultHours",
  "calendar.grants",
  "calendar.rules",
  "calendar.recurrenceDates",
  "hiring.interviewers",
  "hiring.scorecardScores",
  "security-events.streams",
  "leave.balances",
  "vercel-marketplace.installations",
  "vercel-marketplace.resources",
  "expenses.expenses",
];

function undeclared(): string[] {
  const found: string[] = [];

  for (const [name, module] of Object.entries(SQL_MODULES)) {
    for (const [logical, table] of Object.entries(module.names?.tables ?? {})) {
      if ("tenant" in table.columns && table.lifecycle === undefined) {
        found.push(`${name}.${logical}`);
      }
    }
  }

  return found;
}

describe("tenant table lifecycle", () => {
  it("every tenant table declares its lifecycle or is listed", () => {
    expect(undeclared()).toEqual(UNDECLARED);
  });
});

/**
 * `data_lifecycle_tables()` lists every declared table `hasTable` accepts, by
 * name, so a table no migration creates would match an app's own table of that
 * name.
 */
describe("tables an option creates", () => {
  const CASES = [
    {
      block: "activities",
      option: "recordings",
      tables: ["recordings", "segments", "notes", "actions"],
      parent: "recordings",
    },
    {
      block: "bookings",
      option: "recurring",
      tables: ["series"],
      parent: "series",
    },
    {
      block: "orders",
      option: "kitchen",
      tables: ["kitchenStations", "kitchenRoutes", "preparations"],
      parent: "kitchenStations",
    },
  ] as const;

  const present = (
    { block, tables }: (typeof CASES)[number],
    entry: NonNullable<BlockSqlLayout["modules"]>[string],
  ): string[] => {
    const ctx = moduleContext(block, { modules: { [block]: entry } });

    return tables.filter((table) => ctx.hasTable(table));
  };

  it.each(CASES)("$block has them only with $option on", (each) => {
    const options = { [each.option]: true };

    expect(present(each, { options })).toEqual(each.tables);
    expect(present(each, {})).toEqual([]);
    expect(present(each, { options, tables: { [each.parent]: null } })).toEqual(
      [],
    );
  });
});
