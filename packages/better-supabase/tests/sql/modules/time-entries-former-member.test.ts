import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const text = renderBlocks(["time-entries"])
  .map((file) => file.contents)
  .join("\n");

function body(name: string): string {
  const start = text.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  const open = text.indexOf("as $$", start);

  return text.slice(open, text.indexOf("$$;", open + 5));
}

describe("time entries for a former member", () => {
  it.each(["stop_timer", "running_timer", "running_timers"])(
    "%s checks the track permission",
    (name) => {
      expect(body(name)).toContain("'time_entries.track'");
    },
  );

  it("withdraw_timesheet lets the owner in only with the track permission", () => {
    expect(body("withdraw_timesheet")).toMatch(
      /[=] auth\.uid\(\), false\) and coalesce\(better_supabase\.can\('tenant', v_sheet\."tenant_id", 'time_entries\.track'\)/,
    );
  });
});
