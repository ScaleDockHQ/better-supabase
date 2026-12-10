import { describe, expect, it } from "vitest";

import { createDeals } from "../../src/blocks/deals/index.ts";
import { projectPage } from "../../src/blocks/projects/page.ts";
import { createTasks } from "../../src/blocks/tasks/index.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";

/**
 * Deals, tasks and initiatives name their hard delete `purge` (ADR 1293). The
 * old `remove` stays one minor release as a deprecated alias that calls the old
 * SQL function, which records both events.
 */

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

describe("purge names", () => {
  it("purges a deal and keeps remove as the alias", async () => {
    const t = transport({ purge_deal: true, delete_deal: true });
    const deals = createDeals({ transport: t });

    expect(await deals.purge("d1").orThrow()).toBe(true);
    // oxlint-disable-next-line typescript/no-deprecated -- tests the alias.
    expect(await deals.remove("d1").orThrow()).toBe(true);
    expect(t.calls).toEqual([
      ["purge_deal", { deal: "d1" }],
      ["delete_deal", { deal: "d1" }],
    ]);
  });

  it("purges one task or many, and in bulk", async () => {
    const set = { ids: ["w1"], skipped: [] };

    const t = transport({
      purge_task: true,
      purge_tasks: set,
      delete_tasks: set,
    });

    const tasks = createTasks({ transport: t });

    expect(await tasks.purge("w1").orThrow()).toBe(true);
    expect(await tasks.purge(["w1"]).orThrow()).toEqual(set);
    await tasks.bulk(["w1"], "purge").orThrow();
    // oxlint-disable-next-line typescript/no-deprecated -- tests the alias.
    await tasks.remove(["w1"]).orThrow();
    await tasks.bulk(["w1"], "remove").orThrow();
    expect(t.calls.map(([fn]) => fn)).toEqual([
      "purge_task",
      "purge_tasks",
      "purge_tasks",
      "delete_tasks",
      "delete_tasks",
    ]);
  });

  it("archives, restores and purges an initiative", async () => {
    const t = transport({ archive_initiative: true, purge_initiative: true });
    // SAFETY: the initiative calls use no part of the page.
    const parts = {} as Parameters<typeof projectPage>[0]["parts"];

    const projects = projectPage({ transport: t, parts }, () =>
      AsyncResult.err(dbError("unexpected", "unused")),
    );

    await projects.archiveInitiative("i1").orThrow();
    await projects.restoreInitiative("i1").orThrow();
    await projects.purgeInitiative("i1").orThrow();
    expect(t.calls).toEqual([
      ["archive_initiative", { initiative: "i1", archived: true }],
      ["archive_initiative", { initiative: "i1", archived: false }],
      ["purge_initiative", { initiative: "i1" }],
    ]);
  });
});
