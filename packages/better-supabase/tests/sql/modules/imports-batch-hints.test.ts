import { describe, expect, it } from "vitest";

import { raisesWithoutCode } from "../../../src/cli/doctor/error-codes.ts";
import { moduleBody } from "../../../src/sql/render.ts";
import { primeFiles } from "../../helpers/prime-statements.ts";

describe("the batch import function", () => {
  it("gives every raise a hint code, with a batch target", async () => {
    const sql =
      moduleBody("imports", {
        modules: {
          queue: { options: { backend: "table" } },
          imports: {
            options: {
              targets: {
                widget: {
                  subjectType: "widget",
                  write: "public.import_widget",
                  batch: "public.import_widget_batch",
                },
              },
            },
          },
        },
      }) ?? "";

    expect(sql).toContain("a batch target returns one result per item");

    await primeFiles([{ text: sql }]);
    const lines = sql.split("\n");

    // 'dry run' (BSDRY) is the block's own rollback signal, caught inside.
    const missing = raisesWithoutCode({ path: "imports.sql", text: sql })
      .map((finding) => Number(/:(\d+) /u.exec(finding.message)?.[1]))
      .map((line) => lines[line - 1]?.trim() ?? "")
      .filter((line) => !line.includes("'BSDRY'"));

    expect(missing).toEqual([]);
  });
});
