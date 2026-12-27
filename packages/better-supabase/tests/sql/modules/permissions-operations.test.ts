import { describe, expect, it } from "vitest";

import {
  moduleOperations,
  OPERATIONS,
} from "../../../src/sql/modules/permissions-model.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";
import { readLifecycle } from "../../fixtures/lifecycle-rows.ts";

const operationFn = (sql: string): string => {
  const start = sql.indexOf("better_supabase.operation_permission(op text)");

  return sql.slice(start, sql.indexOf("$$;", start));
};

const accessSql = (
  names: readonly string[],
  layout: Parameters<typeof renderBlocks>[1] = {},
): string =>
  renderBlocks(names, layout)
    .filter((file) => file.module === "permissions" && file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

describe("OPERATIONS", () => {
  it("keys every operation <module>.<action>", () => {
    for (const name of Object.keys(OPERATIONS)) {
      expect(name).toMatch(/^[a-z][a-z-]*\.[A-Za-z]+$/);
    }
  });

  it("gives each module its actions by name", () => {
    expect(moduleOperations("organizations").update).toBe(
      "organization.update",
    );
    expect(moduleOperations("audit")).toEqual({
      read: "audit.read",
      readAll: "audit.read",
      revert: "audit.revert",
    });
  });
});

describe("operation_permission", () => {
  it("answers the installed modules' operations after renames", async () => {
    const operations = [
      "audit.read",
      "audit.revert",
      "billing.read",
      "audit.unknown",
      "audit",
      "",
    ];

    const rows = await readLifecycle<{ readonly key: string | null }>(
      ["permissions", "audit"],
      { modules: { audit: { permissions: { read: "logs.read" } } } },
      `select better_supabase.operation_permission(op) as key from unnest(array[${operations.map((op) => `'${op}'`).join(", ")}, null]) with ordinality as o(op, n) order by n`,
    );

    expect(rows.map((row) => row.key)).toEqual([
      "logs.read",
      "audit.revert",
      null,
      null,
      null,
      null,
      null,
    ]);
  });

  it("does not change with the installed blocks", () => {
    expect(operationFn(accessSql(["permissions", "audit"]))).toBe(
      operationFn(accessSql(["permissions", "audit", "webhooks"])),
    );
  });

  it("lets the provider's operations take precedence", () => {
    const sql = operationFn(
      accessSql(["permissions", "audit"], {
        accessProvider: {
          ...moduleProvider,
          operations: {
            "audit.revert": { permission: "audit.undo" },
            "invoices.void": { permission: "billing.manage" },
          },
        },
      }),
    );

    expect(sql).toContain("when 'audit.revert' then 'audit.undo'");
    expect(sql).toContain("when 'invoices.void' then 'billing.manage'");
  });
});
