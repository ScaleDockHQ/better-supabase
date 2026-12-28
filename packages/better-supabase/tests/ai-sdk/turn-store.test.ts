import { describe, expect, it } from "vitest";

import type { TurnStore } from "../../src/ai-sdk/turn-store.ts";

import { runTurnStep, turnStepCalls } from "../../src/ai-sdk/turn-store.ts";

type Turns = TurnStore<{ id: string }>;

/** A store that records its calls in order. */
function store(calls: [string, unknown][] = []): Turns {
  return {
    apiVersion: 1,
    claim: async (input) => {
      calls.push(["claim", input]);

      return { claimed: true, streamId: input.streamId };
    },
    save: async (input) => {
      calls.push(["save", input]);
    },
    requestApprovals: async (input) => {
      calls.push(["requestApprovals", input]);
    },
    decisions: async (input) => {
      calls.push(["decisions", input]);

      return input.approvalIds.map((approvalId) => ({
        approvalId,
        approved: true,
      }));
    },
    expireApprovals: async (input) => {
      calls.push(["expireApprovals", input]);

      return input.approvalIds.map((approvalId) => ({
        approvalId,
        approved: false,
        reason: input.reason,
      }));
    },
    release: async (input) => {
      calls.push(["release", input]);
    },
  };
}

describe("runTurnStep", () => {
  it("runs the store call each step name stands for", async () => {
    const calls: [string, unknown][] = [];
    const turns = store(calls);

    await expect(
      runTurnStep(turns, "claim", { threadId: "t1", streamId: "s1" }),
    ).resolves.toEqual({ claimed: true, streamId: "s1" });

    await runTurnStep(turns, "save", {
      threadId: "t1",
      message: { id: "m1" },
      parentId: null,
      status: "complete",
    });

    await runTurnStep(turns, "approvals", {
      threadId: "t1",
      messageId: "m1",
      requests: [],
    });

    await expect(
      runTurnStep(turns, "decisions", { threadId: "t1", approvalIds: ["a1"] }),
    ).resolves.toEqual([{ approvalId: "a1", approved: true }]);

    await expect(
      runTurnStep(turns, "expire", {
        threadId: "t1",
        approvalIds: ["a1"],
        reason: "expired",
      }),
    ).resolves.toEqual([
      { approvalId: "a1", approved: false, reason: "expired" },
    ]);

    await runTurnStep(turns, "release", {
      threadId: "t1",
      streamId: "s1",
      status: "completed",
    });

    expect(calls.map(([name]) => name)).toEqual([
      "claim",
      "save",
      "requestApprovals",
      "decisions",
      "expireApprovals",
      "release",
    ]);
    expect(calls[1]?.[1]).toEqual({
      threadId: "t1",
      message: { id: "m1" },
      parentId: null,
      status: "complete",
    });
    expect(calls.at(-1)?.[1]).toEqual({
      threadId: "t1",
      streamId: "s1",
      status: "completed",
    });
  });

  it("lets a store failure through, so the engine retries the step", async () => {
    const turns = {
      ...store(),
      release: () => Promise.reject(new Error("offline")),
    };

    await expect(
      runTurnStep(turns, "release", {
        threadId: "t1",
        streamId: "s1",
        status: "failed",
      }),
    ).rejects.toThrow("offline");
  });

  it("names a step for every store method", () => {
    expect(Object.keys(turnStepCalls(store())).toSorted()).toEqual([
      "approvals",
      "claim",
      "decisions",
      "expire",
      "release",
      "save",
    ]);
  });
});
