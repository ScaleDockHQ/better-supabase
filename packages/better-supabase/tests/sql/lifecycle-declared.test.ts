import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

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
 * `data_lifecycle_tables()` lists a table by name, so a listed table that no
 * migration creates would match an app's own table of that name.
 */
describe("tables an option creates", () => {
  const CASES = [
    {
      block: "activities",
      option: "recordings",
      installs: ["organizations", "ai-files", "tasks", "activities"],
      tables: [
        "activity_note_actions",
        "activity_notes",
        "activity_recordings",
        "activity_transcript_segments",
      ],
      parent: "recordings",
    },
    {
      block: "bookings",
      option: "recurring",
      installs: ["organizations", "bookings"],
      tables: ["booking_series"],
      parent: "series",
    },
    {
      block: "orders",
      option: "kitchen",
      installs: ["organizations", "orders"],
      tables: [
        "order_kitchen_routes",
        "order_kitchen_stations",
        "order_line_preparations",
      ],
      parent: "kitchenStations",
    },
  ] as const;

  const listed = (
    { block, installs, tables }: (typeof CASES)[number],
    entry: NonNullable<BlockSqlLayout["modules"]>[string],
  ): string[] => {
    const sql = renderBlocks([...installs, "data-lifecycle"], {
      modules: { [block]: entry },
    })
      .filter((file) => file.module === "data-lifecycle")
      .map((file) => file.contents)
      .join("\n");

    return tables.filter((table) => sql.includes(`'better_supabase.${table}'`));
  };

  it.each(CASES)("$block lists them only with $option on", (each) => {
    const on = { [each.option]: true };

    expect(listed(each, { options: on })).toEqual(each.tables);
    expect(listed(each, {})).toEqual([]);
    expect(
      listed(each, { options: on, tables: { [each.parent]: null } }),
    ).toEqual([]);
  });
});
