import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const text = renderBlocks(["hiring"])
  .map((file) => file.contents)
  .join("\n");

function body(name: string): string {
  const start = text.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  const open = text.indexOf("as $$", start);

  return text.slice(open, text.indexOf("$$;", open + 5));
}

describe("hiring scorecards", () => {
  it("lets an interviewer score only in a tenant they are a member of", () => {
    expect(body("submit_scorecard")).toMatch(
      /auth\.uid\(\)[\s\S]*and v_row\."tenant_id" = any\(array\(select better_supabase\.member_organization_ids\(\)\)\)/,
    );
  });
});
