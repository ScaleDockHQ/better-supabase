import { describe, expect, it } from "vitest";

import { ARTIFACTS } from "./artifact-registry.ts";
import { listing, readEnvFile } from "./regen.ts";

describe("readEnvFile", () => {
  it("reads plain and quoted values and skips comments", () => {
    expect(
      readEnvFile(
        '# stack\nSUPABASE_DB_URL="postgresql://x@127.0.0.1:54322/postgres"\nSUPABASE_URL=http://127.0.0.1:54321\n',
      ),
    ).toEqual({
      SUPABASE_DB_URL: "postgresql://x@127.0.0.1:54322/postgres",
      SUPABASE_URL: "http://127.0.0.1:54321",
    });
  });
});

describe("listing", () => {
  it("prints one row per entry under a header", () => {
    const rows = listing().split("\n");

    expect(rows[0]).toMatch(/^name\s+kind\s+needs\s+check\s+write$/);
    expect(rows).toHaveLength(ARTIFACTS.length + 1);
  });
});
