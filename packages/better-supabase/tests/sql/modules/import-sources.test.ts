import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

describe("import sources", () => {
  it("lists registered sources and every run of the tenant", () => {
    const sql = renderBlocks(["imports"])
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("import_sources");
    expect(sql).toContain("list_import_source_runs");
    expect(sql).toContain('r."tenant_id" = list_import_source_runs.tenant');
    expect(sql).not.toContain("created_by = auth.uid()");
  });

  it("lists a tenant's runs only to a caller who manages its imports", () => {
    const sql = renderBlocks(["imports"])
      .map((file) => file.contents)
      .join("\n");

    const start = sql.indexOf('"better_supabase"."list_import_source_runs"(');
    const body = sql.slice(start, sql.indexOf("$$;", start));

    expect(body).toContain("auth.role() = 'service_role' or");
    expect(body).toContain("list_import_source_runs.tenant, 'imports.manage')");
    expect(body).toContain("IMPORT_FORBIDDEN");
  });
});
