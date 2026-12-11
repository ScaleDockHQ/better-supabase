import { describe, expect, it } from "vitest";

import {
  keysetAfter,
  keysetBefore,
  MAX_UUID,
  MIN_UUID,
} from "../../../src/sql/modules/keyset.ts";

describe("keyset", () => {
  it("compares time and id as a row, the nil uuid standing in for a missing id", () => {
    expect(keysetBefore("x.at", "x.id", "f.before", "f.before_id")).toBe(
      `(f.before is null or (x.at, x.id) < (f.before, coalesce(f.before_id, ${MIN_UUID})))`,
    );
  });

  it("pages forward from the highest id when the cursor has no id", () => {
    expect(keysetAfter("x.at", "x.id", "f.after", "f.after_id")).toBe(
      `(f.after is null or (x.at, x.id) > (f.after, coalesce(f.after_id, ${MAX_UUID})))`,
    );
  });

  it("takes the lowest value of another id type", () => {
    expect(keysetBefore("x.at", "x.id", "f.before", "f.before_id", "0")).toBe(
      "(f.before is null or (x.at, x.id) < (f.before, coalesce(f.before_id, 0)))",
    );
  });
});
