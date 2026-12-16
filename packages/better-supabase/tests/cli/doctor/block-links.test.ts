import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { linksWithoutStore } from "../../../src/cli/doctor/block-links.ts";

const context = (blocks: Record<string, unknown>): DoctorContext =>
  // SAFETY: BS353 reads only the installed blocks of the config.
  ({ config: { blocks } }) as unknown as DoctorContext;

describe("linksWithoutStore", () => {
  it("names a conversion whose link is not recorded", () => {
    const [finding, ...rest] = linksWithoutStore(
      context({ orders: true, quotes: true }),
    );

    expect(rest).toEqual([]);
    expect(finding?.target).toBe("blocks.orders");
    expect(finding?.message).toContain("document-links is not installed");
  });

  it("names a relation kind that relations would record", () => {
    const findings = linksWithoutStore(
      context({ cases: true, tasks: true, "document-links": true }),
    );

    expect(findings.map((finding) => finding.target)).toEqual(["blocks.cases"]);
    expect(findings[0]?.message).toContain("relations is not installed");
  });

  it("stays quiet once the store is installed or no target is", () => {
    expect(
      linksWithoutStore(
        context({ orders: true, quotes: true, "document-links": true }),
      ),
    ).toEqual([]);
    expect(linksWithoutStore(context({ orders: true }))).toEqual([]);
  });
});
