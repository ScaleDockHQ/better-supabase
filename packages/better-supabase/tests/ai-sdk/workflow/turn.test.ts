import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { ModelMessage } from "ai";

import { describe, expect, it, vi } from "vitest";

import type {
  TurnClaim,
  TurnSaveInput,
} from "../../../src/ai-sdk/turn-store.ts";
import type {
  DurableTurnAgentOptions,
  DurableTurnInput,
  DurableTurnStep,
  TurnHook,
  TurnPassResult,
  TurnStep,
} from "../../../src/ai-sdk/workflow/index.ts";
import type { AiMessage } from "../../../src/blocks/ai-chat/message.ts";

import {
  durableSteerToken,
  durableStopToken,
  durableTurn,
  durableTurnToken,
} from "../../../src/ai-sdk/workflow/index.ts";

type DurableTurnAgentResult = TurnPassResult<DurableTurnStep>;

type DurableSaveInput = TurnSaveInput<AiMessage>;

interface Controlled<T> {
  readonly hook: TurnHook<T>;
  push(value: T): void;
}

function controlled<T>(): Controlled<T> {
  const queue: T[] = [];
  let wake: (() => void) | undefined;
  let resolveFirst: (value: T) => void = () => undefined;

  const first = new Promise<T>((resolve) => {
    resolveFirst = resolve;
  });

  const next = async (): Promise<IteratorResult<T>> => {
    if (queue.length === 0) {
      await new Promise<void>((resolve) => {
        wake = resolve;
      });
    }

    return { done: false, value: queue.shift()! };
  };

  const hook: TurnHook<T> = Object.assign(first, {
    [Symbol.asyncIterator]: () => ({ next }),
  });

  return {
    hook,
    push(value) {
      resolveFirst(value);
      queue.push(value);
      wake?.();
    },
  };
}

const user: ModelMessage = {
  role: "user",
  content: [{ type: "text", text: "Delete a.txt" }],
};

const input: DurableTurnInput = {
  chatId: "c1",
  organizationId: "org",
  userId: "user",
  model: "openai/gpt-5",
  messageId: "m1",
  parentId: "u1",
  runId: "run1",
  streamId: "s1",
  messages: [user],
  providerOptions: { gateway: { user: "user" } },
};

const usage = {
  inputTokens: 5,
  inputTokenDetails: {
    noCacheTokens: 5,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
  },
  outputTokens: 2,
  outputTokenDetails: { textTokens: 2, reasoningTokens: 0 },
  totalTokens: 7,
};

function answer(text: string): ModelMessage {
  return { role: "assistant", content: [{ type: "text", text }] };
}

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
      approvalId: "approval-t1",
      toolCallId: "t1",
      signature: "sig",
    },
  ],
};

const askingAgain: ModelMessage = {
  role: "assistant",
  content: [
    {
      type: "tool-call",
      toolCallId: "t2",
      toolName: "remove",
      input: { path: "b.txt" },
    },
    {
      type: "tool-approval-request",
      approvalId: "approval-t2",
      toolCallId: "t2",
    },
  ],
};

interface StepInputs {
  readonly approvalIds: readonly string[];
  readonly reason?: string;
}

interface Harness {
  /** The durations the turn asked `sleep` for. */
  readonly sleeps: number[];
  /** Ends the wait on approvals, as the sleep's timer does. */
  readonly deadline: () => void;
  readonly stop: Controlled<object>;
  readonly turn: Controlled<{ streamId: string; runId: string }>;
  /** Every step but the claim, which `claims` keeps. */
  readonly calls: { name: string; input: unknown }[];
  readonly claims: unknown[];
  readonly steer: Controlled<string>;
  readonly agentArgs: DurableTurnAgentOptions[];
  readonly namespaces: string[];
  phases: (string | undefined)[];
  readonly run: () => ReturnType<typeof durableTurn>;
}

function harness(
  agent: (args: DurableTurnAgentOptions) => Promise<DurableTurnAgentResult>,
  decisions: (input: StepInputs) => unknown[] = () => [],
  options: {
    readonly approvalTimeoutMs?: number;
    readonly persistSteps?: boolean;
    readonly claim?: TurnClaim;
  } = {},
): Harness {
  const claims: unknown[] = [];
  const { claim: _claim, ...deps } = options;
  const sleeps: number[] = [];
  let wake: () => void = () => undefined;
  const stop = controlled<object>();
  const turn = controlled<{ streamId: string; runId: string }>();

  const steer = controlled<string>();

  const tokens = new Map<string, TurnHook<unknown>>([
    [durableStopToken("wrun"), stop.hook],
    [durableTurnToken("wrun"), turn.hook],
    [durableSteerToken("wrun"), steer.hook],
  ]);

  const calls: { name: string; input: unknown }[] = [];
  const agentArgs: DurableTurnAgentOptions[] = [];
  const namespaces: string[] = [];
  const phases: (string | undefined)[] = [];

  const step = vi.fn(async (name: string, stepInput: unknown) => {
    if (name === "claim") {
      claims.push(stepInput);

      return options.claim ?? { claimed: true, streamId: "s1", runId: "run1" };
    }

    calls.push({ name, input: stepInput });

    // SAFETY: the turn passes the step's own input.
    const given = stepInput as StepInputs;

    if (name === "decisions") {
      return decisions(given);
    }

    return name === "expire"
      ? given.approvalIds.map((approvalId) => ({
          approvalId,
          approved: false,
          reason: given.reason,
        }))
      : undefined;
  });

  return {
    sleeps,
    deadline: () => {
      wake();
    },
    stop,
    turn,
    calls,
    claims,
    steer,
    agentArgs,
    namespaces,
    phases,
    run: () =>
      durableTurn(input, {
        runId: "wrun",
        // SAFETY: the map holds a hook for each token the turn asks for.
        createHook: <T>({ token }: { token: string }) =>
          tokens.get(token) as TurnHook<T>,
        setAttributes: async (attributes) => {
          phases.push(attributes["bsb.phase"]);
        },
        getWritable: ({ namespace }) => {
          namespaces.push(namespace);

          return new WritableStream<ModelCallStreamPart>();
        },
        agent: (args) => {
          agentArgs.push(args);

          return agent(args);
        },
        sleep: (durationMs) => {
          sleeps.push(durationMs);

          return new Promise<void>((resolve) => {
            wake = resolve;
          });
        },
        ...deps,
        // SAFETY: the fake answers `decisions` and `expire` with decisions and the rest with nothing.
        step: step as unknown as TurnStep<AiMessage>,
      }),
  };
}

describe("durableTurn", () => {
  it("saves and releases one segment when no approval is asked", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [
        {
          sources: [
            { type: "source", sourceType: "url", id: "s", url: "https://a.b" },
          ],
          providerMetadata: { gateway: { generationId: "gen_1" } },
        },
      ],
      totalUsage: usage,
    }));

    await expect(h.run()).resolves.toEqual({
      status: "completed",
      messageId: "m1",
      segments: 1,
      owned: true,
    });
    expect(h.namespaces).toEqual(["s1"]);
    expect(h.phases).toEqual(["streaming"]);
    expect(h.agentArgs[0]).toMatchObject({
      chatId: "c1",
      runId: "run1",
      messages: [user],
      model: "openai/gpt-5",
      providerOptions: { gateway: { user: "user" } },
    });
    expect(h.calls.map((call) => call.name)).toEqual(["save", "release"]);

    const save = h.calls[0]?.input as DurableSaveInput;

    expect(save).toMatchObject({
      threadId: "c1",
      parentId: "u1",
      runId: "run1",
      status: "complete",
    });
    expect(save.message.id).toBe("m1");
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "text", text: "Done." }),
    );
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "source", url: "https://a.b" }),
    );
    expect(h.calls[1]?.input).toMatchObject({
      streamId: "s1",
      runId: "run1",
      status: "completed",
      usage: {
        inputTokens: 5,
        outputTokens: 2,
        generationId: "gen_1",
        generationIds: ["gen_1"],
      },
    });
  });

  it("adds the gateway cost of every step of a pass", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [
        {
          providerMetadata: { gateway: { cost: "0.001", generationId: "g1" } },
        },
        {
          providerMetadata: { gateway: { cost: "0.002", generationId: "g2" } },
        },
        {
          providerMetadata: { gateway: { cost: "0.003", generationId: "g3" } },
          finishReason: "stop",
        },
      ],
      totalUsage: usage,
    }));

    await h.run();

    expect(h.calls.at(-1)).toMatchObject({
      name: "release",
      input: {
        runId: "run1",
        usage: {
          costMicroUsd: 6000,
          generationId: "g3",
          generationIds: ["g1", "g2", "g3"],
          finishReason: "stop",
        },
      },
    });
  });

  it("waits for the approvals and continues in a new segment", async () => {
    let pass = 0;

    const h = harness(
      async (args) => {
        pass += 1;

        return pass === 1
          ? { messages: [...args.messages, asking], steps: [] }
          : {
              messages: [
                ...args.messages.filter((m) => m.role !== "tool"),
                {
                  role: "tool",
                  content: [
                    {
                      type: "tool-result",
                      toolCallId: "t1",
                      toolName: "remove",
                      output: { type: "json", value: { removed: true } },
                    },
                  ],
                },
                answer("Removed."),
              ],
              steps: [],
            };
      },
      () => [{ approvalId: "approval-t1", approved: true, reason: "ok" }],
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });

    expect(h.calls.map((call) => call.name)).toEqual([
      "save",
      "approvals",
      "release",
    ]);
    expect(h.calls[1]?.input).toEqual({
      threadId: "c1",
      runId: "run1",
      messageId: "m1",
      requests: [
        {
          approvalId: "approval-t1",
          toolCallId: "t1",
          toolName: "remove",
          input: { path: "a.txt" },
          signature: "sig",
        },
      ],
    });

    const waiting = (h.calls[0]!.input as DurableSaveInput).message.parts;

    expect(waiting).toContainEqual(
      expect.objectContaining({
        type: "tool-approval",
        approvalId: "approval-t1",
        state: "requested",
      }),
    );

    h.turn.push({ streamId: "s2", runId: "run2" });

    await expect(running).resolves.toEqual({
      status: "completed",
      messageId: "m1",
      segments: 2,
      owned: true,
    });
    expect(h.namespaces).toEqual(["s1", "s2"]);
    expect(h.phases).toEqual(["streaming", "waiting", "streaming"]);
    expect(h.agentArgs[1]?.runId).toBe("run2");
    expect(h.agentArgs[1]?.messages.at(-1)).toEqual({
      role: "tool",
      content: [
        {
          type: "tool-approval-response",
          approvalId: "approval-t1",
          approved: true,
          reason: "ok",
        },
      ],
    });
    expect(h.calls.map((call) => call.name)).toEqual([
      "save",
      "approvals",
      "release",
      "decisions",
      "save",
      "release",
    ]);

    const saved = (h.calls[4]!.input as DurableSaveInput).message.parts;

    expect(h.calls[4]?.input).toMatchObject({ runId: "run2" });
    expect(saved).toContainEqual(
      expect.objectContaining({
        type: "tool-approval",
        approvalId: "approval-t1",
        state: "approved",
      }),
    );
    expect(saved).toContainEqual(
      expect.objectContaining({ type: "text", text: "Removed." }),
    );
    expect(h.calls[5]?.input).toMatchObject({ streamId: "s2" });
  });

  it("keeps waiting while decisions are missing", async () => {
    let reads = 0;

    const h = harness(
      async (args) => ({ messages: [...args.messages, asking], steps: [] }),
      () => {
        reads += 1;

        return reads === 1
          ? []
          : [{ approvalId: "approval-t1", approved: false }];
      },
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });
    h.turn.push({ streamId: "s2", runId: "run2" });
    await vi.waitFor(() => {
      expect(reads).toBe(1);
    });
    h.stop.push({});

    await expect(running).resolves.toMatchObject({ status: "cancelled" });
    expect(reads).toBe(1);
    expect(h.calls.findLast((call) => call.name === "release")).toEqual({
      name: "release",
      input: {
        threadId: "c1",
        streamId: "s2",
        runId: "run2",
        organizationId: "org",
        status: "cancelled",
      },
    });
  });

  it("ignores a resume for a segment it already ran", async () => {
    let pass = 0;

    const h = harness(
      async (args) => {
        pass += 1;

        return {
          messages: [
            ...args.messages,
            pass === 1 ? asking : pass === 2 ? askingAgain : answer("Done."),
          ],
          steps: [],
        };
      },
      ({ approvalIds }) =>
        approvalIds.map((approvalId) => ({ approvalId, approved: true })),
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });
    h.turn.push({ streamId: "s2", runId: "run2" });
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(7);
    });

    // The route and the event handler may both resume the turn with the
    // segment the database claimed once.
    h.turn.push({ streamId: "s2", runId: "run2" });
    await new Promise((resolve) => {
      setTimeout(resolve, 10);
    });

    expect(h.calls).toHaveLength(7);
    expect(h.agentArgs).toHaveLength(2);

    h.turn.push({ streamId: "s3", runId: "run3" });

    await expect(running).resolves.toMatchObject({
      status: "completed",
      segments: 3,
    });
    expect(h.namespaces).toEqual(["s1", "s2", "s3"]);
    expect(
      h.calls
        .filter((call) => call.name === "release")
        .map((call) => (call.input as { streamId: string }).streamId),
    ).toEqual(["s1", "s2", "s3"]);
  });

  it("denies what is still pending and ends when the wait on approvals runs out", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, asking],
      steps: [],
    }));

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });

    expect(h.sleeps).toEqual([7 * 24 * 60 * 60 * 1000]);

    h.deadline();

    await expect(running).resolves.toEqual({
      status: "cancelled",
      messageId: "m1",
      segments: 1,
      owned: true,
    });
    expect(h.calls.map((call) => call.name)).toEqual([
      "save",
      "approvals",
      "release",
      "expire",
      "save",
    ]);
    expect(h.calls[3]?.input).toEqual({
      threadId: "c1",
      approvalIds: ["approval-t1"],
      reason: "expired",
    });

    const saved = h.calls[4]?.input as DurableSaveInput;

    expect(saved).toMatchObject({ runId: "run1", status: "aborted" });
    expect(saved.message.parts).toContainEqual(
      expect.objectContaining({
        type: "tool-approval",
        approvalId: "approval-t1",
        state: "denied",
        reason: "expired",
      }),
    );
  });

  it("waits on approvals for as long as the app says", async () => {
    const h = harness(
      async (args) => ({ messages: [...args.messages, asking], steps: [] }),
      () => [],
      { approvalTimeoutMs: 60_000 },
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.sleeps).toEqual([60_000]);
    });
    h.deadline();

    await expect(running).resolves.toMatchObject({ status: "cancelled" });
  });

  it("sets no deadline for a turn that asks for nothing", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [],
    }));

    await h.run();

    expect(h.sleeps).toEqual([]);
  });

  it("releases a claimed segment that a later resume replaces", async () => {
    let reads = 0;
    let pass = 0;

    const h = harness(
      async (args) => {
        pass += 1;

        return {
          messages: [...args.messages, pass === 1 ? asking : answer("No.")],
          steps: [],
        };
      },
      () => {
        reads += 1;

        return reads === 1
          ? []
          : [{ approvalId: "approval-t1", approved: false }];
      },
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });
    h.turn.push({ streamId: "s2", runId: "run2" });
    await vi.waitFor(() => {
      expect(reads).toBe(1);
    });
    h.turn.push({ streamId: "s3", runId: "run3" });

    await expect(running).resolves.toMatchObject({
      status: "completed",
      segments: 2,
    });
    expect(h.namespaces).toEqual(["s1", "s3"]);

    const released = h.calls
      .filter((call) => call.name === "release")
      .map((call) => (call.input as { streamId: string }).streamId);

    expect(released).toEqual(["s1", "s2", "s3"]);
    expect(
      h.calls.find(
        (call) =>
          call.name === "release" &&
          (call.input as { streamId: string }).streamId === "s2",
      )?.input,
    ).toMatchObject({ status: "cancelled", runId: "run2" });
  });

  it("stops while it waits on approvals", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, asking],
      steps: [],
    }));

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });
    h.stop.push({});

    await expect(running).resolves.toEqual({
      status: "cancelled",
      messageId: "m1",
      segments: 1,
      owned: true,
    });
    // The approval it waited on is denied, so nothing of the answer stays
    // pending in the database or in the stored message.
    expect(h.calls.map((call) => call.name)).toEqual([
      "save",
      "approvals",
      "release",
      "expire",
      "save",
    ]);
    expect(h.calls[3]?.input).toEqual({
      threadId: "c1",
      approvalIds: ["approval-t1"],
      reason: "stopped",
    });

    const saved = h.calls[4]?.input as DurableSaveInput | undefined;

    expect(saved?.message.parts).toContainEqual(
      expect.objectContaining({ type: "tool-approval", state: "denied" }),
    );
  });

  it("aborts the agent through the stop hook", async () => {
    const h = harness(
      (args) =>
        new Promise((_, reject) => {
          args.abortSignal.addEventListener("abort", () => {
            reject(new Error("aborted"));
          });
        }),
    );

    const running = h.run();
    await vi.waitFor(() => {
      expect(h.agentArgs).toHaveLength(1);
    });
    h.stop.push({});

    await expect(running).resolves.toMatchObject({ status: "cancelled" });
    expect(h.calls[0]?.input).toMatchObject({ status: "aborted" });
    expect(h.calls[1]?.input).toMatchObject({ status: "cancelled" });
  });

  it("saves an error and releases the segment when the agent fails", async () => {
    const h = harness(async () => {
      throw new Error("model down");
    });

    await expect(h.run()).resolves.toMatchObject({ status: "failed" });
    expect(h.calls[0]?.input).toMatchObject({ status: "error" });
    expect(h.calls[1]?.input).toMatchObject({
      status: "failed",
      error: "model down",
    });
  });

  it("keeps the steps a failed pass finished", async () => {
    const h = harness(async (args) => {
      await args.onStepEnd({
        usage,
        finishReason: "tool-calls",
        providerMetadata: { gateway: { cost: "0.001", generationId: "g1" } },
        sources: [
          { type: "source", sourceType: "url", id: "s", url: "https://a.b" },
        ],
        response: {
          modelId: "gpt-5",
          messages: [
            {
              role: "assistant",
              content: [
                { type: "text", text: "Looking it up." },
                {
                  type: "tool-call",
                  toolCallId: "t1",
                  toolName: "lookup",
                  input: { q: "a" },
                },
              ],
            },
            {
              role: "tool",
              content: [
                {
                  type: "tool-result",
                  toolCallId: "t1",
                  toolName: "lookup",
                  output: { type: "json", value: { found: true } },
                },
              ],
            },
          ],
        },
      });

      throw new Error("model down");
    });

    await expect(h.run()).resolves.toMatchObject({ status: "failed" });

    const save = h.calls[0]?.input as DurableSaveInput;

    // The save step adds what the segment's stream carried after this step.
    expect(save).toMatchObject({
      status: "error",
      partial: { streamId: "s1" },
    });
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "text", text: "Looking it up." }),
    );
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "tool-call", toolCallId: "t1" }),
    );
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "tool-result", toolCallId: "t1" }),
    );
    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ type: "source", url: "https://a.b" }),
    );
    expect(h.calls[1]?.input).toMatchObject({
      status: "failed",
      error: "model down",
      usage: {
        inputTokens: 5,
        outputTokens: 2,
        totalTokens: 7,
        costMicroUsd: 1000,
        generationIds: ["g1"],
        responseModel: "gpt-5",
      },
    });
  });

  it("adds the usage of every step a failed pass finished", async () => {
    const h = harness(async (args) => {
      await args.onStepEnd({
        usage,
        providerMetadata: { gateway: { cost: "0.001", generationId: "g1" } },
      });
      await args.onStepEnd({
        usage,
        providerMetadata: { gateway: { cost: "0.002", generationId: "g2" } },
      });

      throw new Error("model down");
    });

    await h.run();

    expect(h.calls[1]?.input).toMatchObject({
      usage: {
        inputTokens: 10,
        outputTokens: 4,
        totalTokens: 14,
        costMicroUsd: 3000,
        generationIds: ["g1", "g2"],
      },
    });
  });

  it("records no usage for a pass that failed before its first step ended", async () => {
    const h = harness(async () => {
      throw new Error("model down");
    });

    await h.run();

    expect(h.calls[0]?.input).toMatchObject({ partial: { streamId: "s1" } });
    expect(h.calls[1]?.input).not.toHaveProperty("usage");
  });

  it("reads the steps of a pass that ended from its result", async () => {
    const h = harness(async (args) => {
      await args.onStepEnd({
        usage,
        providerMetadata: { gateway: { cost: "0.001", generationId: "g1" } },
      });

      return {
        messages: [...args.messages, answer("Done.")],
        steps: [
          {
            providerMetadata: {
              gateway: { cost: "0.001", generationId: "g1" },
            },
          },
        ],
        totalUsage: usage,
      };
    });

    await h.run();

    expect(h.calls[0]?.input).not.toHaveProperty("partial");
    expect(h.calls[1]?.input).toMatchObject({
      usage: { inputTokens: 5, costMicroUsd: 1000, generationIds: ["g1"] },
    });
  });

  it("reports a thrown non-error", async () => {
    const h = harness(() => Promise.reject("boom"));
    await h.run();

    expect(h.calls[1]?.input).toMatchObject({ error: "boom" });
  });

  it("ends failed with the error when the agent returns one", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages],
      steps: [],
      error: new Error("model refused"),
    }));

    await expect(h.run()).resolves.toMatchObject({ status: "failed" });

    expect(
      h.calls.find((call) => call.name === "release")?.input,
    ).toMatchObject({ status: "failed", error: "model refused" });

    expect(h.calls.find((call) => call.name === "save")?.input).toMatchObject({
      status: "error",
    });
  });

  it("gives the agent the turn's context, user and tenant", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [],
    }));

    const seen: DurableTurnAgentOptions<{ projectId: string }>[] = [];
    const contextual = { ...input, context: { projectId: "p1" } };

    await durableTurn(contextual, {
      runId: "wrun",
      // SAFETY: the turn asks for its stop, turn and steer hooks, and none fires here.
      createHook: <T>({ token }: { token: string }) =>
        (token.startsWith("ai-chat-stop")
          ? h.stop.hook
          : token.startsWith("ai-chat-steer")
            ? h.steer.hook
            : h.turn.hook) as TurnHook<T>,
      getWritable: () => new WritableStream<ModelCallStreamPart>(),
      sleep: () => Promise.withResolvers<void>().promise,
      agent: async (args) => {
        seen.push(args);

        return { messages: [...args.messages, answer("Done.")], steps: [] };
      },
      // SAFETY: the fake step answers the claim, and this turn reads no other output.
      step: (async (name: string) =>
        name === "claim"
          ? { claimed: true, streamId: "s1" }
          : undefined) as unknown as TurnStep<AiMessage>,
    });

    expect(seen[0]).toMatchObject({
      userId: "user",
      organizationId: "org",
      context: { projectId: "p1" },
    });
  });

  it("tells the save step where the segment streams are", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [],
    }));

    await h.run();

    expect(h.calls.find((call) => call.name === "save")?.input).toMatchObject({
      streams: { workflowRunId: "wrun", streamIds: ["s1"] },
    });
  });

  it("claims the chat for the workflow run before its first pass", async () => {
    const h = harness(async (args) => ({
      messages: [...args.messages, answer("Done.")],
      steps: [],
    }));

    await h.run();

    expect(h.claims).toEqual([
      {
        engine: "workflow",
        threadId: "c1",
        streamId: "s1",
        model: "openai/gpt-5",
        messageId: "m1",
        externalRunId: "wrun",
      },
    ]);
  });

  it("writes nothing when another turn holds the chat", async () => {
    const agent = vi.fn();

    const h = harness(agent, () => [], {
      claim: { claimed: false, streamId: "other" },
    });

    await expect(h.run()).resolves.toEqual({
      status: "cancelled",
      messageId: "m1",
      segments: 0,
      owned: false,
    });
    expect(agent).not.toHaveBeenCalled();
    expect(h.calls).toEqual([]);
  });

  it("ends without a pass when the stop arrived before the run claimed the chat", async () => {
    const agent = vi.fn();

    const h = harness(agent, () => [], {
      claim: {
        claimed: true,
        streamId: "s1",
        runId: "run1",
        stopRequested: true,
      },
    });

    await expect(h.run()).resolves.toEqual({
      status: "cancelled",
      messageId: "m1",
      segments: 0,
      owned: true,
    });
    expect(agent).not.toHaveBeenCalled();
    expect(h.calls.map((call) => call.name)).toEqual(["save", "release"]);
    expect(h.calls[0]?.input).toMatchObject({ status: "aborted" });
    expect(h.calls[1]?.input).toMatchObject({
      streamId: "s1",
      status: "cancelled",
    });
  });

  it("records the cost of each pass on its own run", async () => {
    const passes = [
      {
        message: asking,
        steps: [
          {
            providerMetadata: {
              gateway: { cost: "0.001", generationId: "g1" },
            },
          },
          {
            providerMetadata: {
              gateway: { cost: "0.002", generationId: "g2" },
            },
          },
        ],
      },
      {
        message: answer("Removed."),
        steps: [
          {
            providerMetadata: {
              gateway: { cost: "0.004", generationId: "g3" },
            },
          },
        ],
      },
    ];

    const h = harness(
      async (args) => {
        const pass = passes[h.agentArgs.length - 1];

        return {
          messages: [...args.messages, ...(pass ? [pass.message] : [])],
          steps: pass?.steps ?? [],
          totalUsage: usage,
        };
      },
      () => [{ approvalId: "approval-t1", approved: true }],
    );

    const running = h.run();

    await vi.waitFor(() => {
      expect(h.calls).toHaveLength(3);
    });
    h.turn.push({ streamId: "s2", runId: "run2" });
    await running;

    const releases = h.calls
      .filter((call) => call.name === "release")
      .map((call) => call.input);

    expect(releases).toMatchObject([
      {
        streamId: "s1",
        runId: "run1",
        usage: { costMicroUsd: 3000, generationIds: ["g1", "g2"] },
      },
      {
        streamId: "s2",
        runId: "run2",
        usage: { costMicroUsd: 4000, generationIds: ["g3"] },
      },
    ]);
  });

  it("saves the answer so far after each step with persistSteps", async () => {
    const h = harness(
      async (args) => {
        await args.onStepEnd({ response: { messages: [answer("One.")] } });
        await args.onStepEnd({ response: { messages: [answer("Two.")] } });

        return {
          messages: [...args.messages, answer("One."), answer("Two.")],
          steps: [],
        };
      },
      () => [],
      { persistSteps: true },
    );

    await h.run();

    expect(h.calls.map((call) => call.name)).toEqual([
      "save",
      "save",
      "save",
      "release",
    ]);
    expect(h.calls.slice(0, 3).map((call) => call.input)).toMatchObject([
      { status: "aborted", runId: "run1" },
      { status: "aborted", runId: "run1" },
      { status: "complete", runId: "run1" },
    ]);
  });

  it("hands the agent what the user sent while the turn runs", async () => {
    const h = harness(async (args) => {
      h.steer.push("Use the staging project.");

      await vi.waitFor(() => {
        expect(args.inbox.size).toBe(1);
      });

      return {
        messages: [...args.messages, answer(args.inbox.take().join(" "))],
        steps: [],
      };
    });

    await h.run();

    const save = h.calls[0]?.input as DurableSaveInput;

    expect(save.message.parts).toContainEqual(
      expect.objectContaining({ text: "Use the staging project." }),
    );
  });

  it("passes the pinned tool order to the agent", async () => {
    const seen: DurableTurnAgentOptions[] = [];

    await durableTurn(
      { ...input, toolOrder: ["search", "read"] },
      {
        runId: "wrun",
        // SAFETY: no hook fires in this turn.
        createHook: <T>() => controlled<T>().hook,
        getWritable: () => new WritableStream<ModelCallStreamPart>(),
        sleep: () => Promise.withResolvers<void>().promise,
        agent: async (args) => {
          seen.push(args);

          return { messages: [...args.messages, answer("Done.")], steps: [] };
        },
        // SAFETY: the fake step answers the claim, and this turn reads no other output.
        step: (async (name: string) =>
          name === "claim"
            ? { claimed: true, streamId: "s1" }
            : undefined) as unknown as TurnStep<AiMessage>,
      },
    );

    expect(seen[0]?.pinnedTools).toEqual(["search", "read"]);
  });
});
