import { describe, expect, it } from "vitest";

import { RETENTION_KINDS } from "../../../src/sql/modules/data-lifecycle-retention.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const purge = (
  names: readonly string[],
  layout: Parameters<typeof renderBlocks>[1] = {},
): string => {
  const all = renderBlocks(names, layout)
    .map((file) => file.contents)
    .join("\n")
    .replaceAll('"', "");

  const start = all.indexOf("function better_supabase.purge_expired_records(");

  return all.slice(start, all.indexOf("\n$$;", start));
};

describe("purge_expired_records", () => {
  it("names the storage limitation kinds", () => {
    expect(RETENTION_KINDS).toContain("applications");
    expect(RETENTION_KINDS).toContain("mail_tracking");
    expect(RETENTION_KINDS).toContain("recordings");
    expect(RETENTION_KINDS).toContain("enrichments");
  });

  it("purges nothing without the owning modules", () => {
    const body = purge(["data-lifecycle"]);

    expect(body).toContain("Only the service role purges expired records");
    expect(body).not.toContain("retention_floor");
    expect(body).not.toContain("v_batch");
  });

  it("purges closed applications, mail tracking and enrichments of installed modules", () => {
    const body = purge(["data-lifecycle", "hiring", "mail-sync", "enrichment"]);

    expect(body).toContain("retention_floor('applications')");
    expect(body).toContain("x.state in ('rejected', 'withdrawn')");
    expect(body).toContain(
      "delete from better_supabase.applications d using doomed",
    );
    expect(body).toContain("retention_floor('mail_tracking')");
    expect(body).toContain(
      "delete from better_supabase.mail_tracking_events d using doomed",
    );
    expect(body).toContain("retention_floor('enrichments')");
    expect(body).not.toContain("retention_floor('recordings')");
  });

  it("keeps rows under a hold or a restriction and past no policy", () => {
    const body = purge(["data-lifecycle", "hiring"]);

    expect(body).toContain(
      "x.updated_at < now() - better_supabase.retention_for_memo('applications', x.tenant_id::text)",
    );
    expect(body).toContain(
      "not better_supabase.is_held_memo('applications', x.tenant_id::text)",
    );
    expect(body).toContain(
      "not better_supabase.is_subject_restricted(x.tenant_id::text, x.candidate_type, x.candidate_id::text)",
    );
    expect(body).toContain("if v_floor is not null then");
  });

  it("deletes recording files and returns their Storage objects", () => {
    const body = purge(["data-lifecycle", "activities", "ai-files"], {
      modules: { activities: { options: { recordings: true } } },
    });

    expect(body).toContain("retention_floor('recordings')");
    expect(body).toContain(
      "delete from better_supabase.ai_files d using doomed where d.id = doomed.file",
    );
    expect(body).toContain("v_objects := v_objects || v_gone;");
    expect(body).toContain("from better_supabase.activity_subjects s");
  });
});
