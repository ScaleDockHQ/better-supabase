import { describe, expect, it } from "vitest";

import {
  moduleOperations,
  OPERATIONS,
} from "../../../src/sql/modules/permissions-model.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";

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
