import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const sequencesSql = (blocks: readonly string[]): string =>
  renderBlocks(blocks)
    .filter((file) => file.module === "sequences")
    .map((file) => file.contents)
    .join("\n");

describe("sequences and notification suppressions", () => {
  it("ends runs to a suppressed address, at the next email step and on insert", () => {
    const sql = sequencesSql(["sequences", "notifications"]);

    expect(sql).toContain(
      `from "better_supabase"."notification_suppressions" x`,
    );
    expect(sql).toContain(
      `perform "better_supabase"."sequence_exit"(v_due, case when v_suppressed = 'bounce' then 'bounced' else 'unsubscribed' end);`,
    );
    expect(sql).toContain(
      'after insert on "better_supabase"."notification_suppressions"',
    );
    expect(sql).toContain(
      "case when new.\"reason\" = 'bounce' then 'bounced' else 'unsubscribed' end",
    );
  });

  it("renders no suppression check without notifications", () => {
    const sql = sequencesSql(["sequences"]);

    expect(sql).not.toContain("notification_suppressions");
    expect(sql).not.toContain("v_suppressed");
  });
});
