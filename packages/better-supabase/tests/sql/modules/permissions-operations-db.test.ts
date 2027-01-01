import { describe, expect, it } from "vitest";

import { readLifecycle } from "../../fixtures/lifecycle-rows.ts";

describe("operation_permission in a database", () => {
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
});
