import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/index.ts";

import { moduleBody as bodyOf } from "../../src/sql/render.ts";

const withoutModel = (module: string, table: string): BlockSqlLayout => ({
  modules: { [module]: { columns: { [table]: { aiModel: null } } } },
});

describe.each([
  ["content", "entries", "content_entries"],
  ["posts", "posts", "posts"],
])("the AI origin of %s", (module, logical, table) => {
  it("adds four columns, their check and an index on the reviewer", () => {
    const sql = bodyOf(module);

    expect(sql).toContain('add column "ai_model" text');
    expect(sql).toContain(
      '"ai_reviewed_by" uuid references auth.users (id) on delete set null',
    );
    expect(sql).toContain(`bsb_${table}_ai_origin_check`);
    expect(sql).toContain(`${table}_ai_reviewed_by_idx`);
  });

  it("refuses a marker when the table has no column for the model", () => {
    const sql = bodyOf(module, withoutModel(module, logical));

    expect(sql).not.toContain("ai_generated_at");
    expect(sql).toContain("the table has no AI origin columns");
    expect(sql).toContain("'aiOrigin', null::jsonb");
  });
});
