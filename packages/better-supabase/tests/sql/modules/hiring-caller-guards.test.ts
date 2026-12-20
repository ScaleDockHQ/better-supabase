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

describe("hiring and ended sessions", () => {
  const withSessions = renderBlocks(["hiring", "sessions"])
    .map((file) => file.contents)
    .join("\n");

  it.each([
    "upsert_job",
    "apply_to_job",
    "close_application",
    "submit_scorecard",
    "schedule_interview",
    "save_knockout_questions",
    "answer_knockout_questions",
    "applications_due_for_retention",
    "set_application_retention",
    "erase_expired_applications",
  ])("%s checks session_active with the sessions block", (name) => {
    const start = withSessions.indexOf(
      `create or replace function "better_supabase"."${name}"(`,
    );

    const open = withSessions.indexOf("as $$", start);

    const fnBody = withSessions.slice(
      open,
      withSessions.indexOf("$$;", open + 5),
    );

    expect(fnBody).toContain("better_supabase.session_active()");
  });

  it("leaves the check out without the sessions block", () => {
    expect(text).not.toContain("ACTOR_SESSION_ENDED");
  });
});
