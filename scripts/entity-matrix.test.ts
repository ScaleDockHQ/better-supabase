import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";
import {
  ENTITY_MATRIX_PAGE,
  entityMatrix,
  withEntityMatrix,
} from "./entity-matrix.ts";

describe("the entity matrix generated from the manifests", () => {
  it("keeps the entity matrix page current", () => {
    const report = readFileSync(ENTITY_MATRIX_PAGE, "utf-8");

    expect(withEntityMatrix(report)).toBe(report);
  });

  it("has a row for every declared entity", () => {
    const matrix = entityMatrix();

    for (const block of BLOCK_MANIFESTS) {
      for (const key of Object.keys(block.entities ?? {})) {
        expect(matrix).toContain(`| ${block.name}`);
        expect(matrix).toContain(key);
      }
    }
  });

  it("reports write safety on every editable entity", () => {
    const matrix = entityMatrix();

    expect(matrix).toContain("Expected version");
    expect(matrix).toContain("Idempotent");

    const invoice = matrix
      .split("\n")
      .find((line) => /^\| invoices\s+\|.*\| invoice\s+\|/.test(line));

    expect(invoice).toMatch(/\| y\s+\| create\s+\|$/);
  });

  it("returns undefined for a page without markers", () => {
    expect(withEntityMatrix("# No markers")).toBeUndefined();
  });
});
