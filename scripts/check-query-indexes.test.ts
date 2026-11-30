import { describe, expect, it } from "vitest";

import {
  checkQueryIndexes,
  queryIndexProblems,
  queryPatternCounts,
} from "./check-query-indexes.ts";

describe("queryPatternCounts", () => {
  it("counts tenant matches with is not distinct from and id columns cast to text", () => {
    expect(
      queryPatternCounts({
        "a.sql": `select 1 from t x where x."tenant_id" is not distinct from v_tenant and x."id"::text = p_id;`,
        "b.sql": `select 1 from t x where (x."tenant_id" = v_tenant or (x."tenant_id" is null and v_tenant is null)) and x."id" = better_supabase.try_column_type(p_id, (null::t)."id");`,
      }),
    ).toEqual({
      "id-cast-to-text": { "a.sql": 1 },
      "tenant-not-distinct": { "a.sql": 1 },
    });
  });
});

describe("queryIndexProblems", () => {
  it("accepts counts equal to the baseline", () => {
    expect(
      queryIndexProblems(
        { "id-cast-to-text": { "a.sql": 2 } },
        { "id-cast-to-text": { "a.sql": 2 } },
      ),
    ).toEqual([]);
  });

  it("flags a file that gains a match and one the baseline overcounts", () => {
    expect(
      queryIndexProblems(
        { "id-cast-to-text": { "a.sql": 3, "b.sql": 1 } },
        { "id-cast-to-text": { "a.sql": 2, "c.sql": 1 } },
      ),
    ).toEqual([
      expect.stringContaining("a.sql has 3 id-cast-to-text filters"),
      expect.stringContaining("b.sql has 1 id-cast-to-text filters"),
      expect.stringContaining("c.sql has 0 id-cast-to-text filters, fewer"),
    ]);
  });
});

describe("checkQueryIndexes", () => {
  it("holds for the repository", () => {
    expect(checkQueryIndexes()).toEqual([]);
  });
});
