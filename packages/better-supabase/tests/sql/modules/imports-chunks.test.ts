import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

// The chunk lifecycle (ADR 1223): maintenance clears the items of ended runs
// after keepFailedItems and cancels a stale run only when staleAfter is set.
const imports = (options: Readonly<Record<string, unknown>> = {}): string =>
  renderBlocks(["audit", "imports"], { modules: { imports: { options } } })
    .filter((file) => file.module === "imports")
    .map((file) => file.contents)
    .join("\n");

describe("import chunk maintenance", () => {
  it("keeps a failed chunk's items for 7 days and leaves runs alone by default", () => {
    const sql = imports();

    expect(sql).toContain(
      'create or replace function "better_supabase"."import_chunk_maintenance"()',
    );
    expect(sql).toContain("interval '7 days'");
    expect(sql).not.toContain("'stale'");
  });

  it("cancels a run whose heartbeat is older than staleAfter", () => {
    const sql = imports({
      chunks: { keepFailedItems: "2 days", staleAfter: "30 minutes" },
    });

    expect(sql).toContain("interval '2 days'");
    expect(sql).toContain("interval '30 minutes'");
    expect(sql).toContain("'stale'");
  });

  it("fails a stale run with onStale: 'fail' and requires closed staging when asked", () => {
    const sql = imports({
      chunks: {
        staleAfter: "30 minutes",
        onStale: "fail",
        requireClosedStaging: true,
      },
    });

    expect(sql).toContain("IMPORT_RUN_STALE");

    // One more import.failed than with onStale: "cancel": the stale run's.
    const failedEvents = (onStale: string): number =>
      renderBlocks(["outbox", "imports"], {
        modules: {
          imports: { options: { chunks: { staleAfter: "1 hour", onStale } } },
        },
      })
        .filter((file) => file.module === "imports")
        .map((file) => file.contents)
        .join("\n")
        .match(/'import\.failed'/gu)?.length ?? 0;

    expect(failedEvents("fail")).toBe(failedEvents("cancel") + 1);
    expect(sql).toContain("IMPORT_STAGING_OPEN");
    expect(imports()).not.toContain("IMPORT_STAGING_OPEN");
  });

  it("refuses an onStale or requireClosedStaging it does not know", () => {
    expect(() => imports({ chunks: { onStale: "drop" } })).toThrow(/onStale/u);
    expect(() => imports({ chunks: { requireClosedStaging: "yes" } })).toThrow(
      /requireClosedStaging/u,
    );
  });

  it("refuses an interval it cannot render", () => {
    expect(() => imports({ chunks: { keepFailedItems: "1 week" } })).toThrow(
      /keepFailedItems/u,
    );
  });
});
