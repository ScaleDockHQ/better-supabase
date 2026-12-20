import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const STANDALONE = { expenses: { tables: { reports: null, lines: null } } };

const bodies = (
  names: readonly string[],
  sessions: Record<string, unknown> = {},
): Map<string, string> => {
  const sql = renderBlocks(names, {
    modules: { ...STANDALONE, sessions: { options: sessions } },
  })
    .filter((file) => file.module === "expenses")
    .map((file) => file.contents)
    .join("\n");

  return new Map(
    [...sql.matchAll(/create or replace function (\S+?)\(/g)].map((match) => {
      const start = match.index;

      return [match[1] ?? "", sql.slice(start, sql.indexOf("\n$$;", start))];
    }),
  );
};

describe("expenses with the sessions block", () => {
  it("refuses an ended session in every function a user calls", () => {
    const functions = bodies(["expenses", "sessions"]);

    for (const name of [
      "create_expense",
      "submit_expense",
      "purge_expense",
      "get_expense",
      "list_expenses",
      "upsert_expense_category",
    ]) {
      expect(functions.get(`"better_supabase"."${name}"`)).toContain(
        "if not (select better_supabase.session_active()) then",
      );
    }

    expect(functions.get(`"better_supabase"."expense_guard"`)).not.toContain(
      "session_active()",
    );
  });

  it("leaves the functions alone without the block or with policies off", () => {
    for (const functions of [
      bodies(["expenses"]),
      bodies(["expenses", "sessions"], { policies: false }),
    ]) {
      expect(
        [...functions.values()].some((body) => body.includes("session_active")),
      ).toBe(false);
    }
  });
});
