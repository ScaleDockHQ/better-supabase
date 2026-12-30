import type { ModelMessage } from "ai";
import type { ActionEvent } from "chat";

import { createMockState } from "@chat-adapter/tests";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { HookNotFoundError } from "workflow/errors";

import type { TurnStore } from "../../src/ai-sdk/turn-store.ts";
import type { TurnHook } from "../../src/ai-sdk/workflow/turn-blocks.ts";
import type {
  DurableTurnAgentOptions,
  DurableTurnDeps,
  DurableTurnInput,
  DurableTurnStep,
} from "../../src/ai-sdk/workflow/turn.ts";
import type { AiMessage } from "../../src/blocks/ai-chat/message.ts";
import type { StopActionChat } from "../../src/chat-sdk/stop.ts";
import type { InboxTurnStopResult } from "../../src/chat-sdk/turn-stop.ts";

import { runTurnStep } from "../../src/ai-sdk/turn-store.ts";
import {
  durableStopToken,
  durableTurn,
} from "../../src/ai-sdk/workflow/turn.ts";
import { INBOX_STOP_ACTION, stopOnAction } from "../../src/chat-sdk/stop.ts";
import { inboxTurnStop, turnStopKey } from "../../src/chat-sdk/turn-stop.ts";
import { inboxTurnStore } from "../../src/chat-sdk/turn-store.ts";
import { turnInbox } from "./turn-inbox.ts";

/** The hooks of a World, by token: what a run created and what was sent to it. */
interface WorldHook {
  readonly runId: string;
  readonly queue: unknown[];
  readonly waiting: ((payload: unknown) => void)[];
}

const world = new Map<string, WorldHook>();

function hookOf(token: string, runId: string): WorldHook {
  const hook = world.get(token) ?? { runId, queue: [], waiting: [] };

  world.set(token, hook);

  return hook;
}

function found(token: string): WorldHook {
  const hook = world.get(token);

  if (hook === undefined) {
    throw new HookNotFoundError(token);
  }

  return hook;
}

// SAFETY: structural stand-ins for the members the thread helpers import.
vi.mock(
  import("workflow/api"),
  () =>
    ({
      start: vi.fn(),
      getRun: (runId: string) => ({ runId }),
      getHookByToken: async (token: string) => ({
        token,
        runId: found(token).runId,
      }),
      resumeHook: async (token: string, payload: unknown) => {
        const hook = found(token);
        const waiter = hook.waiting.shift();

        if (waiter === undefined) {
          hook.queue.push(payload);
        } else {
          waiter(payload);
        }

        return { token, runId: hook.runId };
      },
    }) as never,
);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => ({}) }) as never,
);

const { resumeThreadHook, threadRunToken } =
  await import("../../src/workflow-sdk/thread-runs.ts");

const THREAD = "inbox:i1:c1";
const TENANT = "org";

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

const question: ModelMessage = {
  role: "user",
  content: [{ type: "text", text: "Refund order 7, please." }],
};

const says = (text: string): ModelMessage => ({
  role: "assistant",
  content: [{ type: "text", text }],
});

const asksApproval: ModelMessage = {
  role: "assistant",
  content: [
    { type: "text", text: "I need a colleague to approve the refund." },
    {
      type: "tool-call",
      toolCallId: "t1",
      toolName: "refund",
      input: { order: 7 },
    },
    { type: "tool-approval-request", approvalId: "ap1", toolCallId: "t1" },
  ],
};

const turnOf = (streamId: string): DurableTurnInput => ({
  chatId: THREAD,
  organizationId: TENANT,
  userId: "bot",
  model: "openai/gpt-5",
  messageId: `answer-${streamId}`,
  parentId: "in1",
  runId: "run1",
  streamId,
  messages: [question],
  providerOptions: { gateway: {} },
});

/** A hook of the fake World, as `createHook` of `workflow` returns one. */
function hookStandIn<T>(token: string, runId: string): TurnHook<T> {
  const hook = hookOf(token, runId);

  const next = (): Promise<T> =>
    new Promise<T>((resolve) => {
      // SAFETY: the test sends each hook the payload its turn block reads.
      const deliver = resolve as (payload: unknown) => void;

      if (hook.queue.length > 0) {
        deliver(hook.queue.shift());
      } else {
        hook.waiting.push(deliver);
      }
    });

  return {
    // oxlint-disable-next-line unicorn/no-thenable -- a Workflow SDK hook is awaited, so its stand-in is a thenable
    then: (onfulfilled, onrejected) => next().then(onfulfilled, onrejected),
    [Symbol.asyncIterator]: () => ({
      next: async () => ({ done: false as const, value: await next() }),
    }),
    getConflict: async () => null,
  };
}

type Agent = DurableTurnDeps["agent"];

/** What a `"use workflow"` function hands `durableTurn`, on the fake World. */
function runtimeOf(
  runId: string,
  store: TurnStore<AiMessage>,
  agent: Agent,
  onPhase: (phase: string | undefined) => void = () => undefined,
): DurableTurnDeps {
  return {
    runId,
    createHook: ({ token }) => hookStandIn(token, runId),
    sleep: () => new Promise<void>(() => {}),
    step: (name, input) => runTurnStep(store, name, input),
    setAttributes: async (attributes) => {
      onPhase(attributes["bsb.phase"]);
    },
    getWritable: () => new WritableStream(),
    agent,
  };
}

type Handler = (event: ActionEvent) => void | Promise<void>;

/** A bot whose stop button the test presses. */
function fakeChat(): StopActionChat & {
  readonly press: (threadId: string) => Promise<void>;
} {
  const handlers: Handler[] = [];

  return {
    abortTurn: async () => undefined,
    onAction: (_ids, handler) => {
      handlers.push(handler);
    },
    press: async (threadId) => {
      for (const handler of handlers) {
        // SAFETY: the handler reads only the ids of the event.
        await handler({ actionId: INBOX_STOP_ACTION, threadId } as ActionEvent);
      }
    },
  };
}

/** The thread with its stop button wired to the turn's stop hook. */
function setup(active: string | null = null) {
  const fake = turnInbox({ active });
  const state = createMockState();
  const chat = fakeChat();
  const results: InboxTurnStopResult[] = [];

  const approvals = {
    requestApprovals: vi.fn(async () => undefined),
    decisions: vi.fn(async () => []),
    expireApprovals: vi.fn(
      async (input: {
        readonly approvalIds: readonly string[];
        readonly reason: string;
      }) =>
        input.approvalIds.map((approvalId) => ({
          approvalId,
          approved: false,
          reason: input.reason,
        })),
    ),
  };

  const store = inboxTurnStore<AiMessage>({
    inbox: fake.inbox,
    stops: state,
    approvals,
  });

  const stop = inboxTurnStop({
    inbox: fake.inbox,
    state,
    resume: (threadId, payload) =>
      resumeThreadHook(threadId, payload, {
        tenant: TENANT,
        token: durableStopToken,
      }),
  });

  stopOnAction(chat, {
    stop: async (threadId) => {
      results.push(await stop(threadId));
    },
  });

  return {
    ...fake,
    state,
    store,
    approvals,
    results,
    stop,
    press: () => chat.press(THREAD),
    /** What `startForThread` does: the run is admitted with the thread's hook. */
    admit: (runId: string) => hookOf(threadRunToken(THREAD, TENANT), runId),
    /** The run ended, so the World dropped its hooks. */
    end: (runId: string) => {
      for (const [token, hook] of world) {
        if (hook.runId === runId) {
          world.delete(token);
        }
      }
    },
  };
}

beforeEach(() => {
  world.clear();
});

describe("a stop from the thread", () => {
  it("ends a turn that has not claimed the conversation yet, without a pass", async () => {
    const thread = setup();
    const agent = vi.fn<Agent>();

    thread.admit("wrun_1");
    await thread.press();

    expect(thread.results).toEqual([
      { outcome: "requested", runId: "wrun_1", reason: "stopped" },
    ]);

    const result = await durableTurn(
      turnOf("s1"),
      runtimeOf("wrun_1", thread.store, agent),
    );

    expect(result).toEqual({
      status: "cancelled",
      messageId: "answer-s1",
      segments: 0,
      owned: true,
    });
    expect(agent).not.toHaveBeenCalled();
    expect(thread.outbound()).toEqual([]);
    expect(thread.active()).toBeNull();
    await expect(thread.state.get(turnStopKey(THREAD))).resolves.toBeNull();
  });

  it("leaves the thread's next turn alone after it stopped one before its claim", async () => {
    const thread = setup();

    thread.admit("wrun_1");
    await thread.press();

    await durableTurn(
      turnOf("s1"),
      runtimeOf("wrun_1", thread.store, vi.fn<Agent>()),
    );

    thread.end("wrun_1");
    thread.admit("wrun_2");

    const result = await durableTurn(
      turnOf("s2"),
      runtimeOf("wrun_2", thread.store, async (args) => ({
        messages: [...args.messages, says("The refund is on its way.")],
        steps: [],
        totalUsage: usage,
      })),
    );

    expect(result.status).toBe("completed");
    expect(thread.outbound().map((message) => message.body)).toEqual([
      "The refund is on its way.",
    ]);
  });

  it("aborts the pass of a turn that streams, and keeps what it wrote", async () => {
    const thread = setup();
    let streaming: () => void = () => undefined;

    const started = new Promise<void>((resolve) => {
      streaming = resolve;
    });

    const agent = vi.fn<Agent>(async (args: DurableTurnAgentOptions) => {
      const step: DurableTurnStep = {
        usage,
        response: { messages: [says("Let me look up order 7.")] },
      };

      await args.onStepEnd(step);
      streaming();

      return new Promise((_resolve, reject) => {
        args.abortSignal.addEventListener("abort", () => {
          reject(new Error("the model call was aborted"));
        });
      });
    });

    thread.admit("wrun_1");

    const turn = durableTurn(
      turnOf("s1"),
      runtimeOf("wrun_1", thread.store, agent),
    );

    await started;

    expect(thread.active()).toBe("s1");

    await thread.press();

    await expect(turn).resolves.toEqual({
      status: "cancelled",
      messageId: "answer-s1",
      segments: 1,
      owned: true,
    });

    expect(thread.results).toEqual([{ outcome: "stopped", runId: "wrun_1" }]);
    expect(agent.mock.calls[0]?.[0].abortSignal.aborted).toBe(true);
    expect(thread.outbound()).toMatchObject([
      {
        body: "Let me look up order 7.",
        metadata: { ai_generated: true, turn_status: "aborted" },
      },
    ]);
    expect(thread.active()).toBeNull();
    await expect(thread.state.get(turnStopKey(THREAD))).resolves.toBeNull();
  });

  it("ends a turn that waits on an approval, and denies what is pending", async () => {
    const thread = setup();
    let waits: () => void = () => undefined;

    const waiting = new Promise<void>((resolve) => {
      waits = resolve;
    });

    const agent = vi.fn<Agent>(async (args) => ({
      messages: [...args.messages, asksApproval],
      steps: [],
      totalUsage: usage,
    }));

    thread.admit("wrun_1");

    const turn = durableTurn(
      turnOf("s1"),
      runtimeOf("wrun_1", thread.store, agent, (phase) => {
        if (phase === "waiting") {
          waits();
        }
      }),
    );

    await waiting;

    expect(thread.approvals.requestApprovals).toHaveBeenCalledOnce();
    expect(thread.active()).toBeNull();

    await thread.press();

    await expect(turn).resolves.toEqual({
      status: "cancelled",
      messageId: "answer-s1",
      segments: 1,
      owned: true,
    });

    expect(thread.results).toEqual([{ outcome: "stopped", runId: "wrun_1" }]);
    expect(thread.approvals.expireApprovals).toHaveBeenCalledExactlyOnceWith({
      threadId: THREAD,
      approvalIds: ["ap1"],
      reason: "stopped",
    });
    expect(agent).toHaveBeenCalledOnce();
    expect(thread.outbound().map((message) => message.body)).toEqual([
      "I need a colleague to approve the refund.",
    ]);
    expect(thread.active()).toBeNull();
  });
});

describe("inboxTurnStop", () => {
  it("does nothing for a thread without a run and without a stream", async () => {
    const thread = setup();

    await expect(thread.stop(THREAD)).resolves.toEqual({ outcome: "idle" });
    await expect(thread.state.get(turnStopKey(THREAD))).resolves.toBeNull();

    await expect(
      thread.store.claim({ threadId: THREAD, streamId: "s1" }),
    ).resolves.toEqual({ claimed: true, streamId: "s1" });
  });

  it("stops the stream that holds the conversation when its run claims again", async () => {
    const thread = setup("s1");

    await expect(thread.stop(THREAD)).resolves.toEqual({
      outcome: "requested",
      streamId: "s1",
      reason: "stopped",
    });

    const claim = { threadId: THREAD, streamId: "s1", externalRunId: "wrun_1" };

    await expect(thread.store.claim(claim)).resolves.toEqual({
      claimed: true,
      streamId: "s1",
      stopRequested: true,
    });

    // A claim step that runs twice answers the same.
    await expect(thread.store.claim(claim)).resolves.toMatchObject({
      stopRequested: true,
    });

    await thread.store.release({
      threadId: THREAD,
      streamId: "s1",
      status: "cancelled",
    });

    await expect(
      thread.store.claim({ threadId: THREAD, streamId: "s2" }),
    ).resolves.toEqual({ claimed: true, streamId: "s2" });
  });

  it("never stops the turn of another run or stream", async () => {
    const thread = setup();

    thread.admit("wrun_1");
    await thread.stop(THREAD);

    await expect(
      thread.store.claim({
        threadId: THREAD,
        streamId: "s9",
        externalRunId: "wrun_9",
      }),
    ).resolves.toEqual({ claimed: true, streamId: "s9" });
  });

  it("stops a run that created its hook while the stop was being recorded", async () => {
    const thread = setup();

    const resume = vi
      .fn()
      .mockResolvedValueOnce({ runId: "wrun_1", resumed: false })
      .mockResolvedValueOnce({ runId: "wrun_1", resumed: true });

    const stop = inboxTurnStop({
      inbox: thread.inbox,
      state: thread.state,
      resume,
      reason: "the contact asked a person",
    });

    await expect(stop(THREAD)).resolves.toEqual({
      outcome: "stopped",
      runId: "wrun_1",
    });

    expect(resume).toHaveBeenCalledWith(THREAD, {
      reason: "the contact asked a person",
    });
    await expect(thread.state.get(turnStopKey(THREAD))).resolves.toBeNull();
  });

  it("loses a stop before the claim when the store has no stop state", async () => {
    const thread = setup("s1");
    const store = inboxTurnStore({ inbox: thread.inbox });

    await thread.stop(THREAD);

    await expect(
      store.claim({ threadId: THREAD, streamId: "s1" }),
    ).resolves.toEqual({ claimed: true, streamId: "s1" });
  });
});
