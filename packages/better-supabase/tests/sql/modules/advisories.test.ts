import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const BASE = ["memberships", "permissions", "subjects", "advisories"];

const sqlOf = (modules: readonly string[] = BASE): string =>
  renderBlocks(modules, {})
    .filter((file) => file.module === "advisories")
    .map((file) => file.contents)
    .join("\n");

describe("advisories module", () => {
  it("renders the tables and the VEX status check", () => {
    const sql = sqlOf();

    for (const table of [
      "advisory_products",
      "advisory_product_versions",
      "sbom_components",
      "vulnerabilities",
      "vex_statements",
      "advisory_vulnerabilities",
    ]) {
      expect(sql).toContain(`"better_supabase"."${table}"`);
    }

    expect(sql).toContain(
      "'not_affected', 'affected', 'fixed', 'under_investigation'",
    );
  });

  it("keeps an immutable revision per publication", () => {
    const sql = sqlOf();

    expect(sql).toContain(`"better_supabase"."advisory_revisions"`);
    expect(sql).toMatch(
      /insert into "better_supabase"\."advisory_revisions"[^;]+v_revision/u,
    );
    expect(sql).toContain("ADVISORY_REVISION_IMMUTABLE");
    expect(sql).toContain(
      `"get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)`,
    );
  });

  it("refuses affected without an action statement and versions the VEX document", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      "affected needs an action_statement: what users should do about it",
    );
    expect(sql).toMatch(/vex_version" = y\."vex_version" \+ 1/u);
  });

  it("registers the permission keys and the enrichment functions", () => {
    const sql = sqlOf();

    expect(sql).toContain("advisories.write");
    expect(sql).toContain("advisories.publish");
    expect(sql).toContain("record_vulnerability_enrichment");
    expect(sql).toContain("vulnerabilities_due");
  });

  it("adds relation kinds only for the blocks that are installed", () => {
    const all = renderBlocks([...BASE, "relations", "incidents", "risks"], {})
      .map((file) => file.contents)
      .join("\n");

    expect(all).toContain("reported_as");
    expect(all).toContain("tracked_as");
    expect(sqlOf([...BASE, "relations"])).not.toContain("reported_as");
  });
});
