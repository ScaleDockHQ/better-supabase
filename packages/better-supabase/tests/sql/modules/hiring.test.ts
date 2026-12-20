import { describe, expect, it } from "vitest";

import { renderBlocks } from "../app-columns.ts";

const body = (
  module: string,
  layout: Parameters<typeof renderBlocks>[1] = {},
): string =>
  renderBlocks([module], layout)
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

describe("hiring module", () => {
  it("adds row columns and row expressions to the hiring events' payloads", () => {
    const sql = renderBlocks(["hiring", "outbox"], {
      modules: {
        hiring: {
          events: {
            payload: {
              "application.created": {
                jobTitle: {
                  sql: "(select title from jobs where id = {row}.job_id)",
                },
                source: "source",
              },
              "application.hired": { source: "source" },
              "job_opening.opened": { slug: "slug" },
            },
          },
        },
      },
    })
      .filter((file) => file.module === "hiring")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toMatch(
      /emit_event\('application\.created'.*'jobTitle', \(\(select title from jobs where id = v_row\.job_id\)\), 'source', v_row\."source"\)\)/u,
    );
    expect(sql).toMatch(
      /emit_event\('application\.hired'.*'source', new\."source"\)\)/u,
    );
    expect(sql).toMatch(
      /emit_event\('job_opening\.opened'.*'slug', v_job\."slug"\)\)/u,
    );
    expect(sql).not.toMatch(
      /emit_event\('application\.rejected'.*jsonb_build_object\('source'/u,
    );
  });

  it("binds applications to a pipeline per job before pipelines renders", () => {
    const files = renderBlocks(["hiring"]);
    const modules = files.map((file) => file.module);

    expect(modules.indexOf("hiring")).toBeLessThan(
      modules.indexOf("pipelines"),
    );

    const pipelines = files
      .filter((file) => file.module === "pipelines")
      .map((file) => file.contents)
      .join("\n");

    expect(pipelines).toContain(
      'create trigger bsb_pipeline_application before insert or update of "stage_id", "pipeline_id", "owner_id" on "better_supabase"."applications"',
    );
    expect(pipelines).toContain('new."job_id"::text');
  });

  it("checks the per-action keys and inserts required extra columns", () => {
    const sql = body("hiring", {
      modules: {
        hiring: {
          permissions: {
            create: "hiring.apply",
            score: "hiring.score",
            jobsCreate: "jobs.create",
            jobsUpdate: "jobs.update",
          },
          options: { extraColumns: { slug: "text not null" } },
        },
      },
    });

    expect(sql).toContain("'hiring.apply'");
    expect(sql).toContain("'hiring.score'");
    expect(sql).toContain("(upsert_job.job is null and");
    expect(sql).toContain("'jobs.create'");
    expect(sql).toContain("'jobs.update'");
    expect(sql).toMatch(/"status", "slug"\)\n\s+values \(/u);
    expect(sql).toContain(
      `(jsonb_populate_record(null::"better_supabase"."job_openings", jsonb_build_object('slug', upsert_job.attrs -> 'fields' -> 'slug')))."slug"`,
    );

    const update = body("hiring", {
      modules: { hiring: { permissions: { jobsUpdate: "jobs.update" } } },
    });

    expect(update).toContain("'jobs.update'");
    expect(update).toContain("'hiring.manage'");
  });

  it("writes application extra columns through apply_to_job", () => {
    const sql = body("hiring", {
      modules: {
        hiring: { options: { applicationExtraColumns: { referral: "text" } } },
      },
    });

    expect(sql).toContain('"applications" add column "referral" text');
    expect(sql).toContain(
      "source text, owner uuid, fields jsonb default null)",
    );
    expect(sql).toContain("'fields', jsonb_build_object('referral'");
    expect(body("hiring")).not.toContain("fields jsonb default null)");
  });

  it("takes another candidate type and renders nothing in custom mode", () => {
    expect(
      body("hiring", {
        modules: { hiring: { options: { candidate: "contact" } } },
      }),
    ).toContain("coalesce(apply_to_job.candidate ->> 'type', 'contact')");
    expect(
      body("hiring", { modules: { hiring: { mode: "custom" } } }),
    ).not.toContain("apply_to_job");
  });
});
