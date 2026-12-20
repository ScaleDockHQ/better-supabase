import { dbError, toProblem } from "better-supabase";
import { describe, expect, it } from "vitest";

import { CODE_PROBLEMS, KIND_PROBLEMS } from "../../lib/problem-types";

const BASE = "https://bettersupabase.com/problems/";

describe("problem types", () => {
  it("gives every type URI one anchor", () => {
    const ids = [...KIND_PROBLEMS, ...CODE_PROBLEMS].map(({ id }) => id);

    expect(new Set(ids).size).toBe(ids.length);
    expect(ids).toContain("invoice-unit-invalid");
    expect(ids).toContain("cursor-invalid");
  });

  it("anchors the type a problem answers with", () => {
    const coded = toProblem(
      dbError("forbidden", "No", { code: "PERMISSION_DENIED" }),
    );

    const kind = toProblem(dbError("foreign_key", "Missing"));

    expect(CODE_PROBLEMS.map(({ id }) => `${BASE}${id}`)).toContain(coded.type);
    expect(KIND_PROBLEMS.map(({ id }) => `${BASE}${id}`)).toContain(kind.type);
  });
});
