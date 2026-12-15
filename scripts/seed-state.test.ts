import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { exampleMarker } from "./seed-state.ts";

describe("the example seed marker", () => {
  it("is the first row the example seed inserts with a literal id", () => {
    expect(
      exampleMarker(
        "-- note\ninsert into better_supabase.inboxes (id, tenant_id) values\n  ('00000000-0000-4000-8000-00000000e002', 'x');",
      ),
    ).toEqual({
      table: "better_supabase.inboxes",
      id: "00000000-0000-4000-8000-00000000e002",
    });
    expect(exampleMarker("insert into t (name) values ('a');")).toBeUndefined();
  });

  it("is found in the committed example seed", () => {
    const sql = readFileSync(
      join(import.meta.dirname, "../supabase/seeds/example.sql"),
      "utf-8",
    );

    expect(exampleMarker(sql)).toBeDefined();
  });
});
