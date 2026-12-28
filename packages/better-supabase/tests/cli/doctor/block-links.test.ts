import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { linksWithoutStore } from "../../../src/cli/doctor/block-links.ts";
import { resolveConfig } from "../../../src/config/index.ts";

const context = (blocks: readonly string[] | object): DoctorContext =>
  // SAFETY: BS353 reads only the config, and each test passes a form of `blocks`
  // the config accepts.
  ({
    config: resolveConfig({ blocks } as never, "/app"),
  }) as unknown as DoctorContext;

describe("linksWithoutStore", () => {
  it("names a conversion whose link is not recorded", () => {
    const [finding, ...rest] = linksWithoutStore(
      context({ orders: {}, quotes: {} }),
    );

    expect(rest).toEqual([]);
    expect(finding?.target).toBe("blocks.orders");
    expect(finding?.message).toContain("document-links is not installed");
  });

  it("names a relation kind that relations would record", () => {
    const findings = linksWithoutStore(
      context({ cases: {}, tasks: {}, "document-links": {} }),
    );

    expect(findings.map((finding) => finding.target)).toEqual(["blocks.cases"]);
    expect(findings[0]?.message).toContain("relations is not installed");
  });

  it("reports the same links for blocks listed by name", () => {
    const listed = linksWithoutStore(context(["orders", "quotes"]));

    expect(listed.map((finding) => finding.target)).toEqual(["blocks.orders"]);
    expect(listed).toEqual(
      linksWithoutStore(context({ orders: {}, quotes: {} })),
    );
  });

  it("stays quiet once the store is installed or no target is", () => {
    expect(
      linksWithoutStore(
        context({ orders: {}, quotes: {}, "document-links": {} }),
      ),
    ).toEqual([]);
    expect(linksWithoutStore(context({ orders: {} }))).toEqual([]);
  });
});
