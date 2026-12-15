import { describe, expect, it } from "vitest";

import type { InspectionDetail } from "../../../src/blocks/inspections/index.ts";

import { wkbCompletionFile } from "../../../src/blocks/inspections/index.ts";

const AT = Temporal.Instant.from("2026-12-01T10:00:00Z");

const inspection = (
  extra: Partial<InspectionDetail> = {},
): InspectionDetail => ({
  id: "i1",
  organizationId: "org-1",
  number: "AUD-1",
  kind: "site",
  title: "Foundations",
  status: "closed",
  createdAt: AT,
  updatedAt: AT,
  fields: {},
  members: [],
  findings: [],
  assessedControls: [],
  ...extra,
});

const PROJECT = { name: "Villa", address: "Main St 1", permitNumber: "P-9" };

describe("wkbCompletionFile", () => {
  it("is complete with a closed inspection, as-built documents and products", () => {
    const file = wkbCompletionFile({
      project: PROJECT,
      generatedAt: AT,
      inspections: [inspection()],
      documents: [{ title: "Plan", kind: "as-built", reference: "f1" }],
      products: [{ name: "Beam", certificate: "DoP-1" }],
    });

    expect(file.complete).toBe(true);
    expect(file.missing).toEqual([]);
    expect(file.inspections[0]?.number).toBe("AUD-1");
  });

  it("lists what is missing, and leaves cancelled inspections out", () => {
    const file = wkbCompletionFile({
      project: { name: "Villa", address: "Main St 1" },
      generatedAt: AT,
      inspections: [
        inspection({
          findings: [
            {
              id: "f1",
              organizationId: "org-1",
              inspectionId: "i1",
              number: 1,
              type: "major",
              title: "Crack",
              needsCase: true,
              createdAt: AT,
              updatedAt: AT,
            },
          ],
        }),
        inspection({ number: "AUD-2", status: "reporting" }),
        inspection({ number: "AUD-3", status: "canceled" }),
      ],
    });

    expect(file.complete).toBe(false);
    expect(file.missing.map((m) => m.kind)).toEqual([
      "permit_number",
      "finding_without_case",
      "open_inspection",
      "as_built_documents",
      "products",
    ]);
    expect(file.inspections.map((i) => i.number)).toEqual(["AUD-1", "AUD-2"]);
    expect(file.inspections[0]?.findings[0]?.resolved).toBe(false);
  });

  it("reports no closed inspection when there are none", () => {
    const file = wkbCompletionFile({
      project: PROJECT,
      generatedAt: AT,
      inspections: [],
    });

    expect(file.missing[0]?.kind).toBe("inspection");
  });
});
