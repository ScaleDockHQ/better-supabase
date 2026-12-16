import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const render = (
  modules: readonly string[],
): Readonly<Record<string, string>> => {
  const files: Record<string, string> = {};

  for (const file of renderBlocks(["imports", ...modules], {})) {
    files[file.module] = `${files[file.module] ?? ""}\n${file.contents}`;
  }

  return files;
};

describe("pipeline, deal and activity import targets", () => {
  const sql = render(["contacts", "pipelines", "deals", "activities"]);

  it("dispatches each entity to its write function", () => {
    const imports = sql["imports"] ?? "";

    for (const entity of ["pipeline", "pipeline_stage", "deal", "activity"]) {
      expect(imports).toContain(`'${entity}'`);
    }

    for (const name of [
      "import_pipeline",
      "import_pipeline_stage",
      "import_deal",
      "import_activity",
    ]) {
      expect(imports).toContain(`"${name}"`);
    }
  });

  it("writes pipelines and stages through the pipelines functions", () => {
    const pipelines = sql["pipelines"] ?? "";

    expect(pipelines).toContain(
      '"import_pipeline"(run uuid, item jsonb, subject_id text)',
    );
    expect(pipelines).toContain(
      '"import_pipeline_stage"(run uuid, item jsonb, subject_id text)',
    );
    expect(pipelines).toContain('"upsert_pipeline"(');
    expect(pipelines).toContain('"upsert_pipeline_stage"(');
    expect(pipelines).toContain("IMPORT_ITEM_INVALID");
  });

  it("creates deals through create_deal and closes them on a won or lost stage", () => {
    const deals = sql["deals"] ?? "";

    expect(deals).toContain(
      '"import_deal"(run uuid, item jsonb, subject_id text)',
    );
    expect(deals).toContain('"create_deal"(v_tenant');
    expect(deals).toContain('"set_deal_contacts"(');
    expect(deals).toContain("IMPORT_STAGE_ADDED");
    expect(deals).toContain("IMPORT_CLOSE_DATE_DEFAULT");
    expect(deals).toContain("IMPORT_OWNER_UNKNOWN");
  });

  it("logs activities through log_activity and updates them on a re-import", () => {
    const activities = sql["activities"] ?? "";

    expect(activities).toContain(
      '"import_activity"(run uuid, item jsonb, subject_id text)',
    );
    expect(activities).toContain('"log_activity"(v_tenant');
    expect(activities).toContain('"update_activity"(');
    expect(activities).toContain("IMPORT_TITLE_FALLBACK");
  });

  it("renders the pipeline targets without the deals block", () => {
    const only = render(["pipelines"]);

    expect(only["imports"]).toContain("'pipeline_stage'");
    expect(only["imports"]).not.toContain("'deal'");
  });
});
