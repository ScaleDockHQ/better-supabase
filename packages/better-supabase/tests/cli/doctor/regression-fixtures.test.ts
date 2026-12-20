import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { RULES } from "../../../src/cli/doctor/rules.ts";

const FIXTURES = join(import.meta.dirname, "fixtures/regressions");

const rule = RULES.find((candidate) => candidate.code === "BS125")!;

async function checkFixture(file: string) {
  const text = readFileSync(join(FIXTURES, file), "utf-8");

  const context = {
    snapshot: { extras: {} },
    sqlFiles: [{ path: `supabase/schemas/${file}`, text }],
  };

  // SAFETY: BS125 reads only `sqlFiles` and `snapshot.extras`.
  return rule.check(context as unknown as DoctorContext);
}

describe("doctor regression fixture pairs", () => {
  it("fires BS125 on bs125-must-fire.sql and stays silent on bs125-must-not-fire.sql", async () => {
    const positive = await checkFixture("bs125-must-fire.sql");
    const negative = await checkFixture("bs125-must-not-fire.sql");

    expect(positive).toHaveLength(1);
    expect(positive[0]?.target).toBe("public.rename_item(uuid, text)");
    expect(negative).toEqual([]);
  });
});
