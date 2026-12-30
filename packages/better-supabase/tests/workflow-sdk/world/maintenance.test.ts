import { Temporal } from "temporal-polyfill";
import { afterEach, describe, expect, it } from "vitest";

import { provideTemporal } from "../../../src/core/temporal.ts";
import { createMaintenance } from "../../../src/workflow-sdk/world/maintenance.ts";

interface Sent {
  readonly fn: string;
  readonly args: readonly unknown[];
}

function fakeCall(answers: Record<string, unknown[][]>): {
  sent: Sent[];
  call: <T>(fn: string, args: readonly unknown[]) => Promise<T[]>;
} {
  const sent: Sent[] = [];

  return {
    sent,
    call: <T>(fn: string, args: readonly unknown[]) => {
      sent.push({ fn, args });

      // SAFETY: each test queues the rows its function returns.
      return Promise.resolve((answers[fn]?.shift() ?? []) as T[]);
    },
  };
}

const noKey = async (): Promise<undefined> => undefined;

afterEach(() => {
  provideTemporal(undefined);
});

describe("createMaintenance", () => {
  it("claims, sets and releases run keys", async () => {
    const { sent, call } = fakeCall({
      workflow_claim_run_key: [[{ claimed: false, run_id: "wrun_1" }], []],
    });

    const { runKeys } = createMaintenance(call, noKey);

    expect(await runKeys.claim("k", "t1")).toEqual({
      claimed: false,
      runId: "wrun_1",
    });
    expect(await runKeys.claim("k", undefined)).toEqual({
      claimed: false,
      runId: undefined,
    });

    await runKeys.set("k", "wrun_2", "t1");
    await runKeys.release("k", undefined);

    expect(sent.map((entry) => entry.fn)).toEqual([
      "workflow_claim_run_key",
      "workflow_claim_run_key",
      "workflow_set_run_key",
      "workflow_release_run_key",
    ]);
    expect(sent.map((entry) => entry.args)).toEqual([
      ["k", "t1", "5 minutes"],
      ["k", null, "5 minutes"],
      ["k", "wrun_2", "t1"],
      ["k", null],
    ]);
  });

  it("purges in batches until one comes back short", async () => {
    const { sent, call } = fakeCall({
      workflow_purge_runs: [
        [{ workflow_purge_runs: 2 }],
        [{ workflow_purge_runs: 1 }],
      ],
    });

    const total = await createMaintenance(call, noKey).purgeRuns({
      olderThan: "7 days",
      statuses: ["failed"],
      batch: 2,
    });

    expect(total).toBe(3);
    expect(sent[0]?.args).toEqual(["7 days", ["failed"], 2, false]);
  });

  it("purges ended runs older than 30 days by default", async () => {
    const { sent, call } = fakeCall({});

    expect(await createMaintenance(call, noKey).purgeRuns()).toBe(0);
    expect(sent[0]?.args).toEqual([
      "30 days",
      ["completed", "failed", "cancelled"],
      500,
      false,
    ]);
  });

  it("passes skipUnprojected so eve sessions keep their runs until synced", async () => {
    const { sent, call } = fakeCall({});

    await createMaintenance(call, noKey).purgeRuns({ skipUnprojected: true });

    expect(sent[0]?.args[3]).toBe(true);
  });

  it("runs purge backstops in batches until one comes back short", async () => {
    const { sent, call } = fakeCall({
      workflow_purge_backstops: [
        [{ workflow_purge_backstops: 100 }],
        [{ workflow_purge_backstops: 4 }],
      ],
    });

    expect(await createMaintenance(call, noKey).purgeBackstops()).toBe(104);
    expect(sent).toEqual([
      { fn: "workflow_purge_backstops", args: [100] },
      { fn: "workflow_purge_backstops", args: [100] },
    ]);
  });

  it("maps open hooks and their creation time", async () => {
    provideTemporal(Temporal);

    const { sent, call } = fakeCall({
      workflow_open_hooks: [
        [
          {
            hook_id: "hook_1",
            run_id: "wrun_1",
            workflow: "approve",
            tenant_id: null,
            actor_id: "user_1",
            metadata: { step: 1 },
            metadata_cbor: null,
            created_at: "2026-10-27T10:00:00.000Z",
          },
        ],
      ],
    });

    const [hook] = await createMaintenance(call, noKey).openHooks({
      tenantId: "t1",
    });

    expect(hook).toMatchObject({
      hookId: "hook_1",
      runId: "wrun_1",
      workflowName: "approve",
      tenantId: undefined,
      actorId: "user_1",
      metadata: { step: 1 },
    });
    expect(hook?.createdAt.toString()).toBe("2026-10-27T10:00:00Z");
    expect(sent[0]?.args).toEqual(["t1", null, 50]);
  });
});
