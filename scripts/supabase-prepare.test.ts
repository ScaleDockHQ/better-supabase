import { describe, expect, it } from "vitest";

import { prepareSteps } from "./supabase-prepare.ts";

describe("prepareSteps", () => {
  it("creates the signing key when it is missing", () => {
    const steps = prepareSteps({ hasSigningKey: false });

    expect(steps).toHaveLength(1);
    expect(steps[0]?.[1]).toBe("node");
    expect(steps[0]?.[2]).toContain("keys");
  });

  it("does nothing when the signing key exists", () => {
    expect(prepareSteps({ hasSigningKey: true })).toEqual([]);
  });
});
