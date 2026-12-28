import { describe, expect, it, vi } from "vitest";
import { EntityConflictError, WorkflowRunNotFoundError } from "workflow/errors";

import type { WorkflowRunRecord } from "../../src/blocks/workflows/workflows.ts";

import { silentLogger } from "../../src/core/logger.ts";
import { AsyncResult } from "../../src/core/result.ts";

const cancel = vi.fn(async (_options: unknown) => undefined);

const getRun = vi.fn((id: string) => ({
  cancel,
  workflowName: Promise.resolve(`workflow-of-${id}`),
}));

// SAFETY: a structural stand-in for the members the helper imports.
vi.mock(import("workflow/api"), () => ({ getRun }) as never);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => ({}) }) as never,
);

const { cancelRuns, cancelTenantRuns } =
  await import("../../src/workflow-sdk/cancel.ts");

const page = (ids: string[]) => ({
  data: ids.map((runId) => ({ runId, workflowName: "nightly" })),
  cursor: null,
  hasMore: false,
});

/** A mirror that keeps what it is asked to record. */
function mirrorOf(fails = false) {
  const records: WorkflowRunRecord[] = [];

  return {
    records,
    mirror: {
      record: (record: WorkflowRunRecord) => {
        records.push(record);

        if (fails) {
          throw new Error("mirror is down");
        }

        return AsyncResult.ok("id");
      },
    },
  };
}

function worldOf(runs: Record<string, unknown>): never {
  const list = vi.fn(async (params: { status: string }) =>
    page(params.status === "running" ? ["a", "b"] : ["c"]),
  );

  // SAFETY: a structural stand-in for the two World members the helper reads.
  return { runs, analytics: { runs: { list } } } as never;
}

describe("cancelTenantRuns", () => {
  it("uses cancelMany when the World has it", async () => {
    const cancelMany = vi.fn(async ({ runIds }: { runIds: string[] }) => ({
      results: runIds.map((runId) =>
        runId === "b"
          ? { runId, outcome: "failed", code: "x", retryable: true }
          : runId === "c"
            ? { runId, outcome: "already_cancelled" }
            : { runId, outcome: "cancelled" },
      ),
    }));

    const result = await cancelTenantRuns("t1", {
      world: worldOf({ cancelMany }),
      reason: "offboarded",
    });

    expect(result).toMatchObject({
      ok: true,
      data: {
        cancelled: ["a"],
        settled: ["c"],
        failed: [{ runId: "b", error: { code: "x", retryable: true } }],
      },
    });
    expect(cancelMany.mock.calls[0]?.[0]).toMatchObject({
      cancelReason: "offboarded",
    });
  });

  it("cancels one by one without cancelMany", async () => {
    const refused = new Error("no");

    cancel.mockRejectedValueOnce(refused);
    const result = await cancelTenantRuns("t1", { world: worldOf({}) });

    expect(result).toMatchObject({
      ok: true,
      data: {
        cancelled: ["a", "b"],
        settled: [],
        failed: [{ runId: "c", error: refused }],
      },
    });
  });

  it("counts a run that ended or is gone as settled without cancelMany", async () => {
    cancel
      .mockRejectedValueOnce(new EntityConflictError("terminal"))
      .mockRejectedValueOnce(new WorkflowRunNotFoundError("b"));

    const result = await cancelTenantRuns("t1", { world: worldOf({}) });

    expect(result).toMatchObject({
      ok: true,
      data: { cancelled: ["b"], settled: ["c", "a"], failed: [] },
    });
  });

  it("records the runs the World cancelled in the mirror", async () => {
    const cancelMany = vi.fn(async ({ runIds }: { runIds: string[] }) => ({
      results: runIds.map((runId) =>
        runId === "a"
          ? { runId, outcome: "cancelled" }
          : runId === "b"
            ? { runId, outcome: "already_cancelled" }
            : { runId, outcome: "not_cancellable", status: "completed" },
      ),
    }));

    const { mirror, records } = mirrorOf();

    const result = await cancelTenantRuns("t1", {
      world: worldOf({ cancelMany }),
      mirror,
    });

    expect(result).toMatchObject({
      ok: true,
      data: { cancelled: ["a"], settled: ["c", "b"], failed: [] },
    });
    expect(records).toMatchObject([
      {
        engine: "workflow-sdk",
        externalId: "a",
        definition: "nightly",
        status: "cancelled",
      },
      {
        engine: "workflow-sdk",
        externalId: "b",
        definition: "nightly",
        status: "cancelled",
      },
    ]);
    expect(records[0]?.completedAt).toBeInstanceOf(Temporal.Instant);
  });

  it("records a run cancelled one by one, and none that failed", async () => {
    cancel.mockRejectedValueOnce(new Error("no"));

    const { mirror, records } = mirrorOf();

    await cancelTenantRuns("t1", { world: worldOf({}), mirror });

    expect(records.map((record) => [record.externalId, record.status])).toEqual(
      [
        ["a", "cancelled"],
        ["b", "cancelled"],
      ],
    );
  });

  it("keeps its result when the mirror fails", async () => {
    const { mirror, records } = mirrorOf(true);

    const result = await cancelTenantRuns("t1", {
      world: worldOf({}),
      mirror,
      logger: silentLogger,
    });

    expect(result).toMatchObject({
      ok: true,
      data: { cancelled: ["c", "a", "b"], failed: [] },
    });
    expect(records).toHaveLength(3);
  });

  it("returns an error without a tenant", async () => {
    expect((await cancelTenantRuns("")).ok).toBe(false);
  });

  it("pages the listing up to the limit and passes the workflow name", async () => {
    const list = vi.fn(
      async (params: { status: string; pagination: { cursor?: string } }) =>
        params.pagination.cursor === undefined
          ? {
              data: [{ runId: `${params.status}-1` }],
              cursor: "p2",
              hasMore: true,
            }
          : {
              data: [{ runId: `${params.status}-2` }],
              cursor: null,
              hasMore: true,
            },
    );

    const cancelMany = vi.fn(async ({ runIds }: { runIds: string[] }) => ({
      results: runIds.map((runId) => ({
        runId,
        outcome: runId.endsWith("2") ? "not_found" : "not_cancellable",
      })),
    }));

    const result = await cancelTenantRuns("t1", {
      // SAFETY: a structural stand-in for the two World members the helper reads.
      world: { runs: { cancelMany }, analytics: { runs: { list } } } as never,
      workflowName: "nightly",
      batch: 0,
      limit: 3,
    });

    expect(result).toMatchObject({
      ok: true,
      data: {
        cancelled: [],
        settled: ["pending-1", "pending-2", "running-1"],
        failed: [],
      },
    });
    expect(cancelMany).toHaveBeenCalledTimes(3);
    expect(list.mock.calls[0]?.[0]).toMatchObject({ workflowName: "nightly" });
    expect(cancelMany.mock.calls[0]?.[0]).not.toHaveProperty("cancelReason");
  });

  it("needs a World with analytics", async () => {
    const result = await cancelTenantRuns("t1", { world: {} as never });

    expect(!result.ok && result.error.message).toMatch(
      /needs a World with analytics/u,
    );
  });

  it("passes the reason to each run without cancelMany", async () => {
    cancel.mockClear();
    await cancelTenantRuns("t1", { world: worldOf({}), reason: "gone" });

    expect(cancel).toHaveBeenCalledWith({ cancelReason: "gone" });
  });
});

describe("cancelRuns", () => {
  it("cancels each run with the reason and lists the failures", async () => {
    cancel.mockClear();
    cancel
      .mockResolvedValueOnce(undefined)
      .mockRejectedValueOnce(new Error("gone"))
      .mockResolvedValueOnce(undefined);

    const result = await cancelRuns(["a", "b", "c"], {
      world: worldOf({}),
      reason: "tenant deleted",
      concurrency: 2,
    }).orThrow();

    expect(result.cancelled).toEqual(["a", "c"]);
    expect(result.settled).toEqual([]);
    expect(result.failed.map((entry) => entry.runId)).toEqual(["b"]);
    expect(cancel).toHaveBeenCalledWith({ cancelReason: "tenant deleted" });
  });

  it("uses cancelMany when the World has it, in batches", async () => {
    cancel.mockClear();

    const cancelMany = vi.fn(async ({ runIds }: { runIds: string[] }) => ({
      results: runIds.map((runId) =>
        runId === "b"
          ? { runId, outcome: "not_found" }
          : { runId, outcome: "cancelled" },
      ),
    }));

    const result = await cancelRuns(["a", "b", "c"], {
      world: worldOf({ cancelMany }),
      batch: 2,
    }).orThrow();

    expect(result).toEqual({
      cancelled: ["a", "c"],
      settled: ["b"],
      failed: [],
    });
    expect(cancelMany.mock.calls.map(([request]) => request.runIds)).toEqual([
      ["a", "b"],
      ["c"],
    ]);
    expect(cancel).not.toHaveBeenCalled();
  });

  it("reads each cancelled run's workflow for the mirror", async () => {
    const { mirror, records } = mirrorOf();

    await cancelRuns(["a", "b"], { world: worldOf({}), mirror }).orThrow();

    expect(records).toMatchObject([
      {
        engine: "workflow-sdk",
        externalId: "a",
        definition: "workflow-of-a",
        status: "cancelled",
      },
      {
        engine: "workflow-sdk",
        externalId: "b",
        definition: "workflow-of-b",
        status: "cancelled",
      },
    ]);
  });

  it("cancels nothing for an empty list", async () => {
    cancel.mockClear();

    expect(await cancelRuns([], { world: worldOf({}) }).orThrow()).toEqual({
      cancelled: [],
      settled: [],
      failed: [],
    });
    expect(cancel).not.toHaveBeenCalled();
  });
});
