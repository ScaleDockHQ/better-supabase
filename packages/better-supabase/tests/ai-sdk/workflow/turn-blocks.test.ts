import type { ModelMessage } from "ai";

import { describe, expect, it, vi } from "vitest";

import type {
  TurnDecision,
  TurnStore,
} from "../../../src/ai-sdk/turn-store.ts";
import type {
  TurnHook,
  TurnPassStep,
  TurnResume,
  TurnRuntime,
  TurnStop,
} from "../../../src/ai-sdk/workflow/index.ts";

import { runTurnStep } from "../../../src/ai-sdk/turn-store.ts";
import {
  approvalRequests,
  approvalResponses,
  awaitApprovals,
  claimTurn,
  messageStatusOf,
  persistStep,
  settleTurn,
  startTurn,
  steerStep,
  stopSignal,
  streamTurn,
  turnInbox,
} from "../../../src/ai-sdk/workflow/index.ts";

interface Controlled<T> {
  readonly hook: TurnHook<T>;
  push(value: T): void;
  close(): void;
}

/** A hook the test resumes by hand. */
function controlled<T>(conflict?: string): Controlled<T> {
  const queue: IteratorResult<T>[] = [];
  let wake: (() => void) | undefined;
  const first = Promise.withResolvers<T>();

  const next = async (): Promise<IteratorResult<T>> => {
    if (queue.length === 0) {
      await new Promise<void>((resolve) => {
        wake = resolve;
      });
    }

    return queue.shift()!;
  };

  const hook: TurnHook<T> = Object.assign(first.promise, {
    [Symbol.asyncIterator]: () => ({ next }),
    getConflict: async () =>
      conflict === undefined ? null : { runId: conflict },
  });

  return {
    hook,
    push(value) {
      first.resolve(value);
      queue.push({ done: false, value });
      wake?.();
    },
    close() {
      queue.push({ done: true, value: undefined });
      wake?.();
    },
  };
}

interface Text {
  readonly id: string;
  readonly text: string;
}

interface MemoryStore extends TurnStore<Text> {
  readonly log: string[];
  readonly holder: { streamId: string; externalRunId?: string } | undefined;
  readonly saved: Map<string, { text: string; status: string }>;
  readonly approvals: Map<string, TurnDecision | undefined>;
  readonly released: { streamId: string; status: string; cost?: number }[];
  decide(approvalId: string, approved: boolean): void;
}

/** A turn store over plain maps, with the contract's idempotency. */
function memoryStore(): MemoryStore {
  const log: string[] = [];
  const saved = new Map<string, { text: string; status: string }>();
  const approvals = new Map<string, TurnDecision | undefined>();
  const released: { streamId: string; status: string; cost?: number }[] = [];
  let holder: { streamId: string; externalRunId?: string } | undefined;

  const decided = (ids: readonly string[]): TurnDecision[] =>
    ids.flatMap((id) => approvals.get(id) ?? []);

  return {
    apiVersion: 1,
    log,
    saved,
    approvals,
    released,
    get holder() {
      return holder;
    },
    decide(approvalId, approved) {
      approvals.set(approvalId, { approvalId, approved });
    },
    async claim(input) {
      log.push("claim");

      if (holder !== undefined && holder.streamId !== input.streamId) {
        return { claimed: false, streamId: holder.streamId };
      }

      holder = {
        streamId: input.streamId,
        ...(input.externalRunId === undefined
          ? {}
          : { externalRunId: input.externalRunId }),
      };

      return {
        claimed: true,
        streamId: input.streamId,
        runId: `run:${input.streamId}`,
      };
    },
    async save(input) {
      log.push(`save:${input.status}`);
      saved.set(input.message.id, {
        text: input.message.text,
        status: input.status,
      });
    },
    async requestApprovals(input) {
      log.push("approvals");

      for (const request of input.requests) {
        if (!approvals.has(request.approvalId)) {
          approvals.set(request.approvalId, undefined);
        }
      }
    },
    async decisions(input) {
      log.push("decisions");

      return decided(input.approvalIds);
    },
    async expireApprovals(input) {
      log.push(`expire:${input.reason}`);

      for (const approvalId of input.approvalIds) {
        if (approvals.get(approvalId) === undefined) {
          approvals.set(approvalId, {
            approvalId,
            approved: false,
            reason: input.reason,
          });
        }
      }

      return decided(input.approvalIds);
    },
    async release(input) {
      log.push(`release:${input.status}`);
      released.push({
        streamId: input.streamId,
        status: input.status,
        ...(input.usage?.costMicroUsd === undefined
          ? {}
          : { cost: input.usage.costMicroUsd }),
      });

      if (holder?.streamId === input.streamId) {
        holder = undefined;
      }
    },
  };
}

interface Runtime extends TurnRuntime<Text> {
  readonly hooks: Map<string, Controlled<unknown>>;
  readonly deadline: () => void;
  readonly sleeps: number[];
}

function runtimeOf(store: TurnStore<Text>, runId = "wrun"): Runtime {
  const hooks = new Map<string, Controlled<unknown>>();
  const sleeps: number[] = [];
  let wake: () => void = () => undefined;

  return {
    runId,
    hooks,
    sleeps,
    deadline: () => {
      wake();
    },
    createHook: <T>({ token }: { token: string }) => {
      const hook = hooks.get(token) ?? controlled<unknown>();
      hooks.set(token, hook);

      // SAFETY: the test pushes payloads of the type the block asked for.
      return hook.hook as TurnHook<T>;
    },
    sleep: (durationMs) => {
      sleeps.push(durationMs);

      return new Promise<void>((resolve) => {
        wake = resolve;
      });
    },
    step: (name, input) => runTurnStep(store, name, input),
  };
}

const user: ModelMessage = { role: "user", content: "Delete a.txt" };

const answer = (text: string): ModelMessage => ({
  role: "assistant",
  content: [{ type: "text", text }],
});

const asking: ModelMessage = {
  role: "assistant",
  content: [
    {
      type: "tool-call",
      toolCallId: "t1",
      toolName: "remove",
      input: { path: "a.txt" },
    },
    {
      type: "tool-approval-request",
      approvalId: "a1",
      toolCallId: "t1",
      signature: "sig",
    },
  ],
};

const paid = (cost: string, generationId: string): TurnPassStep => ({
  providerMetadata: { gateway: { cost, generationId } },
});

describe("stopSignal", () => {
  it("aborts and reports the stop that arrives before the work ends", async () => {
    const hook = Promise.withResolvers<TurnStop>();
    const stop = stopSignal(hook.promise);
    const raced = stop.race(new Promise<string>(() => {}));

    hook.resolve({ reason: "user" });

    await expect(raced).resolves.toEqual({ stopped: true, reason: "user" });
    expect(stop.signal.aborted).toBe(true);
  });

  it("returns the work that ends first", async () => {
    const stop = stopSignal(new Promise<TurnStop>(() => {}));

    await expect(stop.race(Promise.resolve(4))).resolves.toEqual({
      stopped: false,
      value: 4,
    });
    expect(stop.signal.aborted).toBe(false);
  });

  it("never stops on a hook that fails", async () => {
    const stop = stopSignal(Promise.reject(new Error("gone")));

    await expect(stop.race(Promise.resolve("done"))).resolves.toEqual({
      stopped: false,
      value: "done",
    });
    expect(stop.signal.aborted).toBe(false);
  });

  it("follows an abort signal the caller already has", async () => {
    const abort = new AbortController();
    const stop = stopSignal(abort.signal);
    const raced = stop.race(new Promise<string>(() => {}));

    expect(stop.signal).toBe(abort.signal);

    abort.abort("closed");

    await expect(raced).resolves.toEqual({ stopped: true, reason: "closed" });
    await expect(stop.stopped).resolves.toEqual({ reason: "closed" });
  });

  it("is stopped at once for a signal that aborted before", async () => {
    const stop = stopSignal(AbortSignal.abort());

    await expect(stop.race(new Promise<string>(() => {}))).resolves.toEqual({
      stopped: true,
      reason: undefined,
    });
  });

  it("leaves a failure of the work that lost the race handled", async () => {
    const hook = Promise.withResolvers<TurnStop>();
    const work = Promise.withResolvers<string>();
    const stop = stopSignal(hook.promise);
    const raced = stop.race(work.promise);

    hook.resolve({});

    await expect(raced).resolves.toMatchObject({ stopped: true });

    work.reject(new Error("aborted"));
    await Promise.resolve();
  });
});

describe("startTurn", () => {
  it("gives the first run of a thread its stop signal", async () => {
    const runtime = runtimeOf(memoryStore());
    const started = await startTurn(runtime, { token: "thread:t1" });

    expect(started.started).toBe(true);

    runtime.hooks.get("thread:t1")?.push({ reason: "user" });

    await expect(
      started.started ? started.stop.stopped : undefined,
    ).resolves.toEqual({ reason: "user" });
  });

  it("answers the run that already holds the thread", async () => {
    const runtime = runtimeOf(memoryStore());
    runtime.hooks.set("thread:t1", controlled<unknown>("wrun-first"));

    await expect(startTurn(runtime, { token: "thread:t1" })).resolves.toEqual({
      started: false,
      runId: "wrun-first",
    });
  });
});

describe("claimTurn", () => {
  it("records the workflow run on the claim the route made", async () => {
    const store = memoryStore();

    await store.claim({ threadId: "t1", streamId: "s1" });

    const claim = await claimTurn(runtimeOf(store), {
      threadId: "t1",
      streamId: "s1",
    });

    expect(claim).toEqual({ claimed: true, streamId: "s1", runId: "run:s1" });
    expect(store.holder).toEqual({ streamId: "s1", externalRunId: "wrun" });
  });

  it("answers the holder to a run that lost the thread", async () => {
    const store = memoryStore();

    await store.claim({ threadId: "t1", streamId: "s2" });

    await expect(
      claimTurn(runtimeOf(store), { threadId: "t1", streamId: "s1" }),
    ).resolves.toEqual({ claimed: false, streamId: "s2" });
  });
});

describe("streamTurn", () => {
  it("adds the cost of every step of a pass", async () => {
    const steps = [
      paid("0.001", "g1"),
      paid("0.002", "g2"),
      paid("0.003", "g3"),
    ];

    const turn = await streamTurn({
      messages: [user],
      run: async () => ({ messages: [user, answer("Done.")], steps }),
    });

    expect(turn).toMatchObject({ status: "completed", threw: false });
    expect(turn.usage).toMatchObject({
      costMicroUsd: 6000,
      generationIds: ["g1", "g2", "g3"],
    });
  });

  it("keeps the steps and the cost of a pass that throws", async () => {
    const turn = await streamTurn({
      messages: [user],
      run: async ({ onStepEnd }) => {
        await onStepEnd({
          ...paid("0.001", "g1"),
          response: { messages: [answer("Looking.")] },
        });

        throw new Error("provider down");
      },
    });

    expect(turn).toMatchObject({
      status: "failed",
      error: "provider down",
      threw: true,
      messages: [user, answer("Looking.")],
    });
    expect(turn.usage).toMatchObject({ costMicroUsd: 1000 });
  });

  it("reports a pass that returns its error", async () => {
    const turn = await streamTurn({
      messages: [user],
      run: async () => ({
        messages: [user],
        steps: [],
        error: new Error("refused"),
      }),
    });

    expect(turn).toMatchObject({
      status: "failed",
      error: "refused",
      threw: false,
    });
  });

  it("ends a pass the stop hook reaches, with the steps it finished", async () => {
    const hook = Promise.withResolvers<TurnStop>();
    const stop = stopSignal(hook.promise);
    const seen: boolean[] = [];

    const turn = await streamTurn({
      messages: [user],
      stop,
      run: async ({ abortSignal, onStepEnd }) => {
        await onStepEnd({
          ...paid("0.002", "g1"),
          response: { messages: [answer("One.")] },
        });
        hook.resolve({});
        await new Promise<void>((resolve) => {
          abortSignal.addEventListener("abort", () => {
            seen.push(abortSignal.aborted);
            resolve();
          });
        });

        throw new Error("aborted");
      },
    });

    expect(turn).toMatchObject({
      status: "cancelled",
      threw: true,
      messages: [user, answer("One.")],
    });
    expect(turn.usage).toMatchObject({ costMicroUsd: 2000 });
    expect(seen).toEqual([true]);
  });

  it("calls onStep with every step so far", async () => {
    const counts: number[] = [];

    await streamTurn({
      messages: [user],
      onStep: (steps) => {
        counts.push(steps.length);
      },
      run: async ({ onStepEnd }) => {
        await onStepEnd({});
        await onStepEnd({});

        return { messages: [user], steps: [{}, {}] };
      },
    });

    expect(counts).toEqual([1, 2]);
  });

  it("reports no usage for a pass that threw before its first step", async () => {
    const turn = await streamTurn({
      messages: [user],
      run: () => Promise.reject("boom"),
    });

    expect(turn).toMatchObject({ status: "failed", error: "boom" });
    expect(turn.usage).toBeUndefined();
  });
});

describe("persistStep and settleTurn", () => {
  it("saves a snapshot that the final save replaces", async () => {
    const store = memoryStore();
    const runtime = runtimeOf(store);

    await persistStep(runtime, {
      threadId: "t1",
      message: { id: "m1", text: "Look" },
      parentId: "u1",
    });

    expect(store.saved.get("m1")).toEqual({ text: "Look", status: "aborted" });

    await settleTurn(runtime, {
      threadId: "t1",
      streamId: "s1",
      message: { id: "m1", text: "Looked." },
      parentId: "u1",
      status: "completed",
    });

    expect(store.saved.get("m1")).toEqual({
      text: "Looked.",
      status: "complete",
    });
  });

  it("records the approvals between the save and the release", async () => {
    const store = memoryStore();

    await settleTurn(runtimeOf(store), {
      threadId: "t1",
      streamId: "s1",
      message: { id: "m1", text: "" },
      parentId: "u1",
      status: "completed",
      messageId: "m1",
      requests: approvalRequests([asking]),
    });

    expect(store.log).toEqual([
      "save:complete",
      "approvals",
      "release:completed",
    ]);
    expect([...store.approvals.keys()]).toEqual(["a1"]);
  });

  it("maps each run status to its message status", () => {
    expect(
      (["completed", "cancelled", "failed"] as const).map(messageStatusOf),
    ).toEqual(["complete", "aborted", "error"]);
  });
});

describe("awaitApprovals", () => {
  function waiting(ids: readonly string[] = ["a1"]) {
    const store = memoryStore();
    const runtime = runtimeOf(store);
    const resume = controlled<TurnResume>();
    const stopHook = Promise.withResolvers<TurnStop>();

    for (const approvalId of ids) {
      store.approvals.set(approvalId, undefined);
    }

    const dropped: TurnResume[] = [];

    const wait = awaitApprovals(runtime, {
      threadId: "t1",
      approvalIds: ids,
      resumes: resume.hook[Symbol.asyncIterator](),
      stop: stopSignal(stopHook.promise),
      seen: (claim) => claim.streamId === "seen",
      drop: async (claim) => {
        dropped.push(claim);
      },
    });

    return { store, runtime, resume, stopHook, dropped, wait };
  }

  it("returns the decisions and the claim of the next pass", async () => {
    const w = waiting();

    w.store.decide("a1", true);
    w.resume.push({ streamId: "s2", runId: "run2" });

    await expect(w.wait).resolves.toEqual({
      outcome: "decided",
      decisions: [{ approvalId: "a1", approved: true }],
      next: { streamId: "s2", runId: "run2" },
    });
    expect(w.runtime.sleeps).toEqual([7 * 24 * 60 * 60 * 1000]);
  });

  it("reads the decisions from the store, not from the hook", async () => {
    const w = waiting();

    w.resume.push({ streamId: "s2", runId: "run2" });
    await vi.waitFor(() => {
      expect(w.store.log).toEqual(["decisions"]);
    });
    w.stopHook.resolve({});

    await expect(w.wait).resolves.toMatchObject({ outcome: "stopped" });
  });

  it("denies what is pending when a stop arrives during the wait", async () => {
    const w = waiting(["a1", "a2"]);

    w.store.decide("a1", true);
    w.stopHook.resolve({ reason: "user" });

    await expect(w.wait).resolves.toEqual({
      outcome: "stopped",
      decisions: [
        { approvalId: "a1", approved: true },
        { approvalId: "a2", approved: false, reason: "stopped" },
      ],
    });
    expect(w.store.log).toEqual(["expire:stopped"]);
  });

  it("drops the claim of a pass a stop keeps from running", async () => {
    const w = waiting(["a1", "a2"]);

    w.store.decide("a1", true);
    w.resume.push({ streamId: "s2", runId: "run2" });
    await vi.waitFor(() => {
      expect(w.store.log).toEqual(["decisions"]);
    });
    w.stopHook.resolve({});

    await expect(w.wait).resolves.toMatchObject({ outcome: "stopped" });
    expect(w.dropped).toEqual([{ streamId: "s2", runId: "run2" }]);
  });

  it("denies what is pending when the deadline passes", async () => {
    const w = waiting();

    w.runtime.deadline();

    await expect(w.wait).resolves.toEqual({
      outcome: "expired",
      decisions: [{ approvalId: "a1", approved: false, reason: "expired" }],
    });
  });

  it("ends closed when the resume hook ends", async () => {
    const w = waiting();

    w.resume.close();

    await expect(w.wait).resolves.toMatchObject({
      outcome: "closed",
      decisions: [{ approvalId: "a1", approved: false, reason: "stopped" }],
    });
  });

  it("skips a claim it handled before", async () => {
    const w = waiting();

    w.resume.push({ streamId: "seen", runId: "run1" });
    w.store.decide("a1", false);
    w.resume.push({ streamId: "s2", runId: "run2" });

    await expect(w.wait).resolves.toMatchObject({
      outcome: "decided",
      next: { streamId: "s2" },
    });
    expect(w.store.log).toEqual(["decisions"]);
  });
});

describe("approvalRequests and approvalResponses", () => {
  it("pairs a request with its tool call and skips the known ones", () => {
    expect(approvalRequests([user, asking])).toEqual([
      {
        approvalId: "a1",
        toolCallId: "t1",
        toolName: "remove",
        input: { path: "a.txt" },
        signature: "sig",
      },
    ]);
    expect(approvalRequests([asking], new Set(["a1"]))).toEqual([]);
  });

  it("builds the tool message the agent continues from", () => {
    expect(
      approvalResponses([
        { approvalId: "a1", approved: true },
        { approvalId: "a2", approved: false, reason: "no" },
      ]),
    ).toEqual({
      role: "tool",
      content: [
        { type: "tool-approval-response", approvalId: "a1", approved: true },
        {
          type: "tool-approval-response",
          approvalId: "a2",
          approved: false,
          reason: "no",
        },
      ],
    });
  });
});

describe("turnInbox and steerStep", () => {
  it("hands out what arrived since the last take", async () => {
    const runtime = runtimeOf(memoryStore());
    const inbox = turnInbox<string>(runtime, { token: "steer:t1" });
    const hook = runtime.hooks.get("steer:t1");

    hook?.push("Use staging.");
    hook?.push("And be brief.");

    await vi.waitFor(() => {
      expect(inbox.size).toBe(2);
    });

    expect(inbox.take()).toEqual(["Use staging.", "And be brief."]);
    expect(inbox.take()).toEqual([]);
    expect(inbox.size).toBe(0);
  });

  it("appends the waiting texts to the step's messages", async () => {
    const runtime = runtimeOf(memoryStore());
    const inbox = turnInbox<string>(runtime, { token: "steer:t1" });
    const prepare = steerStep<ModelMessage>(inbox);

    expect(prepare({ messages: [user] })).toEqual({});

    runtime.hooks.get("steer:t1")?.push("Use staging.");
    runtime.hooks.get("steer:t1")?.push("   ");
    await vi.waitFor(() => {
      expect(inbox.size).toBe(2);
    });

    expect(prepare({ messages: [user] })).toEqual({
      messages: [
        user,
        { role: "user", content: [{ type: "text", text: "Use staging." }] },
      ],
    });
    expect(prepare({ messages: [user] })).toEqual({});
  });
});

/**
 * An app's own turn, composed from the blocks on a store that is not the AI
 * chat block: one run per thread, the ownership check, a pass per approval
 * round and a stop that can arrive at any point.
 */
async function ownTurn(
  runtime: Runtime,
  passes: readonly { message: ModelMessage; steps: TurnPassStep[] }[],
): Promise<string> {
  const started = await startTurn(runtime, { token: "stop:t1" });

  if (!started.started) {
    return `busy:${started.runId}`;
  }

  const resumeHook = runtime.createHook<TurnResume>({ token: "resume:t1" });
  const resumes = resumeHook[Symbol.asyncIterator]();

  const claim = await claimTurn(runtime, { threadId: "t1", streamId: "s1" });

  if (!claim.claimed) {
    return "lost";
  }

  let messages: ModelMessage[] = [user];
  let streamId = claim.streamId;

  for (const pass of passes) {
    const before = messages;

    const turn = await streamTurn({
      messages: before,
      stop: started.stop,
      run: async () => ({
        messages: [...before, pass.message],
        steps: pass.steps,
      }),
    });

    const requests = approvalRequests(turn.messages.slice(before.length));
    ({ messages } = turn);

    await settleTurn(runtime, {
      threadId: "t1",
      streamId,
      message: { id: "m1", text: String(messages.length) },
      parentId: null,
      status: turn.status,
      messageId: "m1",
      requests,
      ...(turn.usage === undefined ? {} : { usage: turn.usage }),
    });

    if (requests.length === 0) {
      return turn.status;
    }

    const waited = await awaitApprovals(runtime, {
      threadId: "t1",
      approvalIds: requests.map((request) => request.approvalId),
      resumes,
      stop: started.stop,
    });

    if (waited.outcome !== "decided") {
      return waited.outcome;
    }

    messages = [...messages, approvalResponses(waited.decisions)];
    ({ streamId } = waited.next);
  }

  return "completed";
}

describe("a turn composed from the blocks", () => {
  const passes = [
    { message: asking, steps: [paid("0.001", "g1"), paid("0.002", "g2")] },
    { message: answer("Removed."), steps: [paid("0.004", "g3")] },
  ];

  it("records the cost of every pass on the pass's own release", async () => {
    const store = memoryStore();
    const runtime = runtimeOf(store);
    const running = ownTurn(runtime, passes);

    await vi.waitFor(() => {
      expect(store.log).toContain("release:completed");
    });
    store.decide("a1", true);
    await store.claim({ threadId: "t1", streamId: "s2" });
    runtime.hooks.get("resume:t1")?.push({ streamId: "s2", runId: "run:s2" });

    await expect(running).resolves.toBe("completed");
    expect(store.released).toEqual([
      { streamId: "s1", status: "completed", cost: 3000 },
      { streamId: "s2", status: "completed", cost: 4000 },
    ]);
    expect(store.holder).toBeUndefined();
  });

  it("stops during the wait on approvals and leaves nothing pending", async () => {
    const store = memoryStore();
    const runtime = runtimeOf(store);
    const running = ownTurn(runtime, passes);

    await vi.waitFor(() => {
      expect(store.log).toContain("release:completed");
    });
    runtime.hooks.get("stop:t1")?.push({ reason: "user" });

    await expect(running).resolves.toBe("stopped");
    expect(store.approvals.get("a1")).toEqual({
      approvalId: "a1",
      approved: false,
      reason: "stopped",
    });
    expect(store.released).toEqual([
      { streamId: "s1", status: "completed", cost: 3000 },
    ]);
    expect(store.holder).toBeUndefined();
  });

  it("lets one run per thread through", async () => {
    const store = memoryStore();
    const runtime = runtimeOf(store, "wrun-second");

    runtime.hooks.set("stop:t1", controlled<unknown>("wrun-first"));

    await expect(ownTurn(runtime, passes)).resolves.toBe("busy:wrun-first");
    expect(store.log).toEqual([]);
  });

  it("writes nothing when the store gave the thread to another turn", async () => {
    const store = memoryStore();

    await store.claim({ threadId: "t1", streamId: "other" });
    store.log.length = 0;

    await expect(ownTurn(runtimeOf(store), passes)).resolves.toBe("lost");
    expect(store.log).toEqual(["claim"]);
  });
});
