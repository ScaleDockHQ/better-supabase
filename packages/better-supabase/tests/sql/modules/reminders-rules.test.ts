import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (): string =>
  renderBlocks(["reminders"], {})
    .filter((file) => file.module === "reminders")
    .map((file) => file.contents)
    .join("\n");

describe("reminder rules", () => {
  it("normalizes a rule and checks the zone before a rule row is written", () => {
    const sql = sqlOf();

    expect(sql).toMatch(
      /create or replace function "better_supabase"\."[a-z_]*normalize_recurrence_rule"\(\)/u,
    );
    expect(sql).toContain("from pg_catalog.pg_timezone_names");
    expect(sql).toContain("REMINDER_TIME_ZONE_INVALID");
    expect(sql).toContain("better_supabase.rrule_normalize(new.");
    expect(sql).toMatch(
      /before insert or update on "better_supabase"\."[a-z_]*rules"/u,
    );
  });

  it("brings the recurrence module the trigger calls", () => {
    const modules = renderBlocks(["reminders"], {}).map((file) => file.module);

    // The trigger is PL/pgSQL, so it binds rrule_normalize when a row is
    // written, not when the function is created.
    expect(modules).toContain("recurrence");
  });
});
