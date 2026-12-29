import type { UIMessageChunk } from "ai";

import { Temporal } from "temporal-polyfill";
import { afterEach, describe, expect, it, vi } from "vitest";
import { HookNotFoundError } from "workflow/errors";

import type { AssistantTurn } from "../../../src/ai-sdk/chat/index.ts";
import type { PromptCache } from "../../../src/ai-sdk/prompt-cache.ts";
import type { DurableChatContext } from "../../../src/ai-sdk/workflow/index.ts";
import type {
  AiApprovalDecisions,
  AiChat,
  AiChatRecord,
  AiDisplacedRun,
  AiRun,
  AiToolApproval,
  AiTurnContinuation,
} from "../../../src/blocks/ai-chat/index.ts";
import type { DbError } from "../../../src/core/errors.ts";

import {
  continueDurableTurn,
  durableChat,
  WORKFLOW_RUN_ID_HEADER,
} from "../../../src/ai-sdk/workflow/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import { redisStreamStore } from "../../../src/streams/redis/index.ts";
import { STREAM_TAIL_INDEX_HEADER } from "../../../src/workflow-sdk/runs.ts";
import { fakeRedis } from "../../streams/fakes.ts";
import { record } from "../chat/fakes.ts";

const api = vi.hoisted(() => ({
  start: vi.fn(),
  getRun: vi.fn(),
  resumeHook: vi.fn(),
}));

vi.mock("workflow/api", () => api);

vi.mock("@ai-sdk/workflow", () => ({
  createModelCallToUIChunkTransform: () => new TransformStream(),
  async *normalizeUIMessageStreamParts(source: AsyncIterable<unknown>) {
    yield* source;
  },
}));

const NOW = Temporal.Instant.from("2030-01-01T00:00:00Z");
const result = <T>(value: T) => AsyncResult.from(async () => ok(value));
const failure = (error: DbError) => AsyncResult.from(async () => err(error));

const CHUNKS: UIMessageChunk[] = [
  { type: "start" },
  { type: "text-start", id: "t" },
  { type: "text-delta", id: "t", delta: "Hi" },
  { type: "text-end", id: "t" },
  { type: "finish" },
];

function readable(chunks: readonly unknown[] = CHUNKS): ReadableStream {
  return new ReadableStream({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(chunk);
      }

      controller.close();
    },
  });
}

function run(over: Partial<AiRun> = {}): AiRun {
  return {
    id: "run1",
    chatId: "c1",
    organizationId: "org",
    ownerId: "user",
    assistantMessageId: "m1",
    streamId: "s1",
    engine: "workflow",
    externalRunId: "wrun",
    model: "openai/gpt-5",
    provider: undefined,
    responseModel: undefined,
    finishReason: undefined,
    status: "running",
    tokens: {
      inputTokens: undefined,
      outputTokens: undefined,
      cacheReadTokens: undefined,
      cacheWriteTokens: undefined,
      reasoningTokens: undefined,
    },
    usage: {},
    costMicroUsd: undefined,
    error: undefined,
    startedAt: NOW,
    endedAt: undefined,
    parentRunId: undefined,
    actorKind: undefined,
    actorId: undefined,
    agentId: undefined,
    agentName: undefined,
    ...over,
  };
}

function approval(over: Partial<AiToolApproval> = {}): AiToolApproval {
  return {
    approvalId: "a1",
    chatId: "c1",
    runId: "run1",
    messageId: "m1",
    tool: "remove",
    toolCallId: "t1",
    input: {},
    decision: "approved",
    reason: undefined,
    signature: undefined,
    decidedBy: "user",
    decidedAt: NOW,
    requestId: undefined,
    consumedAt: undefined,
    createdAt: NOW,
    ...over,
  };
}

/** The next segment, as the database claims it with the last decision. */
const CLAIMED: AiTurnContinuation = {
  continued: true,
  resumed: false,
  chatId: "c1",
  streamId: "s2",
  runId: "run2",
  externalRunId: "wrun",
  messageId: "m1",
  displaced: undefined,
};

const notContinued = (
  reason: "pending" | "not_durable" | "continued" | "busy",
): AiTurnContinuation => ({ continued: false, reason, pending: 0 });

const DISPLACED: AiDisplacedRun = {
  runId: "run0",
  streamId: "s0",
  engine: "workflow",
  externalRunId: "wold",
};

interface Setup {
  readonly chat?: AiChatRecord | DbError;
  readonly runs?: readonly AiRun[];
  readonly approvals?: readonly AiToolApproval[];
  /** What `approvals.decideAll` answers. */
  readonly decisions?: AiTurnContinuation | DbError;
  /** What `runs.continueTurn` answers. */
  readonly continuation?: AiTurnContinuation | DbError;
  readonly stopped?: { streamId: string; runId: string };
  readonly turn?: Partial<AssistantTurn> | Response;
  readonly promptCache?: PromptCache;
  readonly context?: () => Response | { readonly project: string };
  /** Fails every `runs.release` with this error. */
  readonly release?: DbError;
  readonly onStoreError?: (error: DbError, write: "release") => void;
}

function setup(options: Setup = {}) {
  const calls: { name: string; args: unknown[] }[] = [];

  const log =
    <T>(name: string, value: () => ReturnType<typeof result<T>>) =>
    (...args: unknown[]) => {
      calls.push({ name, args });

      return value();
    };

  const chat = options.chat ?? record("c1", { model: "openai/gpt-5" });
  const runs = options.runs ?? [run()];

  const aiRuns = {
    get: log("runs.get", () => {
      const found = runs[0];

      return found ? result(found) : failure(dbError("not_found", "none"));
    }),
    list: log("runs.list", () => result(runs)),
  };

  const chats = {
    chats: {
      get: log("chats.get", () =>
        "kind" in chat ? failure(chat) : result(chat),
      ),
    },
    runs: {
      claim: log("claim", () =>
        result({ claimed: true, streamId: "s", runId: "run2" }),
      ),
      continueTurn: log("continueTurn", () => {
        const turn = options.continuation ?? CLAIMED;

        return "kind" in turn ? failure(turn) : result(turn);
      }),
      release: log("release", () =>
        options.release === undefined ? result(true) : failure(options.release),
      ),
      stop: log("stop", () => result(options.stopped)),
      ...aiRuns,
    },
    approvals: {
      decideAll: log("decideAll", () => {
        const turn = options.decisions ?? CLAIMED;

        return "kind" in turn
          ? failure(turn)
          : result<AiApprovalDecisions>({ turn, approvals: [approval()] });
      }),
      list: log("list", () => result(options.approvals ?? [approval()])),
    },
  };

  const pending: Promise<unknown>[] = [];

  const context: DurableChatContext = {
    // SAFETY: the fakes implement the calls `durableChat` makes.
    chats: chats as unknown as AiChat,
    userId: "user",
    organizationId: "org",
    waitUntil: (promise) => pending.push(promise),
  };

  const turn: AssistantTurn | Response =
    options.turn instanceof Response
      ? options.turn
      : {
          chat: record("c1"),
          streamId: "id1",
          runId: "run2",
          messageId: "id2",
          model: "openai/gpt-5",
          parentId: "u1",
          uiMessages: [],
          messages: [{ role: "user", content: "Hi" }],
          providerOptions: { gateway: {} },
          ...options.turn,
        };

  const prepare = vi.fn(async (..._args: unknown[]) => turn);
  const { client } = fakeRedis();
  const streams = redisStreamStore({ client });
  const workflow = vi.fn(async () => undefined);

  const durable = durableChat({
    assistant: { prepare },
    workflow,
    streams,
    streamTtl: 60,
    ...(options.context === undefined ? {} : { context: options.context }),
    ...(options.promptCache === undefined
      ? {}
      : { promptCache: options.promptCache }),
    ...(options.onStoreError === undefined
      ? {}
      : { onStoreError: options.onStoreError }),
  });

  return {
    durable,
    context,
    chats: context.chats,
    calls,
    prepare,
    pending,
    streams,
    workflow,
  };
}

const post = (body: unknown): Request =>
  new Request("https://app.test/api/chat", {
    method: "POST",
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

const names = (calls: { name: string }[]) => calls.map((call) => call.name);

afterEach(() => {
  vi.resetAllMocks();
});

describe("durableChat respond", () => {
  it("starts the turn's workflow and streams its first segment", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup();
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(200);
    expect(response.headers.get(WORKFLOW_RUN_ID_HEADER)).toBe("wrun");

    const body = await response.text();

    expect(body).toContain('{"type":"start","messageId":"id2"}');
    expect(body).toContain('"delta":"Hi"');

    await Promise.all(s.pending);

    // The assistant's `prepare` claims the run before it stores the message,
    // so the route claims nothing itself.
    expect(s.prepare).toHaveBeenCalledWith({ id: "c1" }, s.context, {
      engine: "workflow",
    });
    expect(names(s.calls)).not.toContain("claim");
    expect(api.start).toHaveBeenCalledWith(
      s.workflow,
      [
        expect.objectContaining({
          chatId: "c1",
          organizationId: "org",
          userId: "user",
          messageId: "id2",
          parentId: "u1",
          runId: "run2",
          streamId: "id1",
        }),
      ],
      {
        attributes: {
          "bsb.tenant": "org",
          "bsb.actor": "user",
          "bsb.key": "ai-chat:c1",
        },
      },
    );
    // The run links itself to the chat in its first step (`claimTurn`).
    expect(names(s.calls)).not.toContain("attach");
    expect(names(s.calls)).not.toContain("claim");
    expect(api.getRun).toHaveBeenCalledWith("wrun");

    const status = await s.streams.status("id1").orThrow();

    expect(status).toBeDefined();
  });

  it("returns the assistant's own response", async () => {
    const s = setup({ turn: new Response(null, { status: 402 }) });
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(402);
  });

  it("starts nothing when the assistant refuses the turn", async () => {
    const s = setup({ turn: new Response(null, { status: 409 }) });
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(409);
    expect(api.start).not.toHaveBeenCalled();
    expect(s.calls).toEqual([]);
  });

  it("releases the claim when the app's context refuses the turn", async () => {
    const s = setup({ context: () => new Response(null, { status: 403 }) });
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(403);
    expect(api.start).not.toHaveBeenCalled();
    expect(s.calls.map((call) => [call.name, call.args[0]])).toEqual([
      ["release", { chatId: "c1", streamId: "id1", status: "cancelled" }],
    ]);
  });

  it("reports a release the database refused", async () => {
    const down = dbError("network", "down");
    const onStoreError = vi.fn();

    const s = setup({
      context: () => new Response(null, { status: 403 }),
      release: down,
      onStoreError,
    });

    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(403);
    expect(onStoreError.mock.calls).toEqual([[down, "release"]]);
  });

  it("releases the claim when the app's context throws", async () => {
    const s = setup({
      context: () => {
        throw new Error("no project");
      },
    });

    await expect(
      s.durable.respond(post({ id: "c1" }), s.context),
    ).rejects.toThrow("no project");
    expect(s.calls.find((call) => call.name === "release")?.args[0]).toEqual({
      chatId: "c1",
      streamId: "id1",
      status: "failed",
      error: "Error: no project",
    });
  });

  it("passes the app's context to the workflow", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup({ context: () => ({ project: "p1" }) });

    await (await s.durable.respond(post({ id: "c1" }), s.context)).text();

    expect(api.start.mock.calls[0]?.[1]).toEqual([
      expect.objectContaining({ context: { project: "p1" } }),
    ]);
  });

  it("fails a turn whose claim has no run", async () => {
    const s = setup({ turn: { runId: undefined } });
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({ code: "AI_CHAT_RUN_FAILED" });
    expect(api.start).not.toHaveBeenCalled();
    expect(
      s.calls.find((call) => call.name === "release")?.args[0],
    ).toMatchObject({ chatId: "c1", streamId: "id1", status: "failed" });
  });

  it("cancels the workflow run a new turn took the chat over from", async () => {
    const cancel = vi.fn(async () => undefined);

    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockImplementation((id: string) =>
      id === "wold" ? { cancel } : { getReadable: () => readable() },
    );
    const s = setup({ turn: { displaced: DISPLACED } });

    await (await s.durable.respond(post({ id: "c1" }), s.context)).text();

    expect(api.getRun).toHaveBeenCalledWith("wold");
    expect(cancel).toHaveBeenCalledOnce();
    expect(cancel.mock.invocationCallOrder[0]).toBeLessThan(
      api.start.mock.invocationCallOrder[0] ?? 0,
    );
    expect(api.resumeHook).not.toHaveBeenCalled();
  });

  it("stops a displaced workflow run it can't cancel", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockImplementation((id: string) =>
      id === "wold"
        ? {
            cancel: async () => {
              throw new Error("world down");
            },
          }
        : { getReadable: () => readable() },
    );
    api.resumeHook.mockRejectedValue(new HookNotFoundError("gone"));
    const s = setup({ turn: { displaced: DISPLACED } });
    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.status).toBe(200);
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-stop:wold", {});

    await response.text();
  });

  it.each([
    ["an in-process run", { ...DISPLACED, engine: "ai-sdk" }],
    ["a run without a workflow", { ...DISPLACED, externalRunId: undefined }],
  ])("leaves %s it displaced to the database", async (_, displaced) => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup({ turn: { displaced } });

    await (await s.durable.respond(post({ id: "c1" }), s.context)).text();

    expect(api.getRun).not.toHaveBeenCalledWith("wold");
  });

  it("releases the claim when the workflow does not start", async () => {
    api.start.mockRejectedValue(new Error("no world"));
    const s = setup();
    const response = await s.durable.respond(post("not json"), s.context);

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({ code: "AI_CHAT_RUN_FAILED" });
    expect(s.calls.find((call) => call.name === "release")?.args[0]).toEqual({
      chatId: "c1",
      streamId: "id1",
      status: "failed",
      error: "Error: no world",
    });
  });

  it("decides approvals and continues the waiting turn", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup();

    const response = await s.durable.respond(
      post({
        id: "c1",
        approvals: [{ approvalId: "a1", approved: true, reason: "ok" }],
      }),
      s.context,
    );

    expect(response.status).toBe(200);
    expect(response.headers.get(WORKFLOW_RUN_ID_HEADER)).toBe("wrun");
    expect(await response.text()).toContain('"messageId":"m1"');
    // One call decides, checks what is pending and claims the segment.
    expect(s.calls.find((call) => call.name === "decideAll")?.args[0]).toEqual({
      chatId: "c1",
      decisions: [{ approvalId: "a1", approved: true, reason: "ok" }],
    });
    expect(names(s.calls)).not.toContain("claim");
    expect(s.prepare).not.toHaveBeenCalled();
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-turn:wrun", {
      streamId: "s2",
      runId: "run2",
    });
  });

  it("continues the waiting turn from the approval response the client sends", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup();

    const response = await s.durable.respond(
      post({
        id: "c1",
        trigger: "submit-message",
        message: {
          id: "m1",
          role: "assistant",
          parts: [
            { type: "text", text: "I can remove it." },
            {
              type: "tool-remove",
              toolCallId: "t1",
              state: "approval-responded",
              input: {},
              approval: { id: "a1", approved: true, reason: "ok" },
            },
            {
              type: "tool-remove",
              toolCallId: "t2",
              state: "approval-responded",
              input: {},
              approval: { id: "a2", approved: false },
            },
            {
              type: "tool-remove",
              toolCallId: "t3",
              state: "approval-requested",
              input: {},
              approval: { id: "a3" },
            },
          ],
        },
      }),
      s.context,
    );

    expect(response.status).toBe(200);
    expect(response.headers.get(WORKFLOW_RUN_ID_HEADER)).toBe("wrun");
    expect(await response.text()).toContain('"messageId":"m1"');
    // No second workflow starts and no message is stored for a continuation.
    expect(s.prepare).not.toHaveBeenCalled();
    expect(api.start).not.toHaveBeenCalled();
    expect(s.calls.find((call) => call.name === "decideAll")?.args[0]).toEqual({
      chatId: "c1",
      decisions: [
        { approvalId: "a1", approved: true, reason: "ok" },
        { approvalId: "a2", approved: false },
      ],
    });
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-turn:wrun", {
      streamId: "s2",
      runId: "run2",
    });
  });

  it.each([
    { id: "c1", message: { id: "m1", role: "assistant", parts: [] } },
    { id: "c1", message: { id: "m1", role: "assistant" } },
    {
      id: "c1",
      message: {
        id: "m1",
        role: "assistant",
        parts: [
          { type: "tool-x", state: "approval-responded", approval: { id: 1 } },
        ],
      },
    },
    {
      message: {
        id: "m1",
        role: "assistant",
        parts: [
          {
            type: "tool-x",
            state: "approval-responded",
            approval: { id: "a1", approved: true },
          },
        ],
      },
    },
  ])("rejects an assistant message it can't continue %#", async (body) => {
    const s = setup();
    const response = await s.durable.respond(post(body), s.context);

    expect(response.status).toBe(400);
    expect(s.prepare).not.toHaveBeenCalled();
    expect(s.calls).toEqual([]);
  });

  it("resumes the segment an earlier call claimed", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup({ decisions: { ...CLAIMED, resumed: true } });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(200);
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-turn:wrun", {
      streamId: "s2",
      runId: "run2",
    });

    await response.text();
  });

  it("cancels the workflow run the continuation took the chat over from", async () => {
    const cancel = vi.fn(async () => undefined);

    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockImplementation((id: string) =>
      id === "wold" ? { cancel } : { getReadable: () => readable() },
    );
    const s = setup({ decisions: { ...CLAIMED, displaced: DISPLACED } });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    await response.text();

    expect(cancel).toHaveBeenCalledOnce();
  });

  it("never cancels the workflow run it continues", async () => {
    const cancel = vi.fn(async () => undefined);

    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockReturnValue({ cancel, getReadable: () => readable() });

    const s = setup({
      decisions: {
        ...CLAIMED,
        displaced: { ...DISPLACED, externalRunId: "wrun" },
      },
    });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    await response.text();

    expect(cancel).not.toHaveBeenCalled();
  });

  it("waits while other approvals of the answer are pending", async () => {
    const s = setup({ decisions: notContinued("pending") });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({
      code: "AI_APPROVALS_PENDING",
    });
    expect(api.resumeHook).not.toHaveBeenCalled();
  });

  it.each([
    { id: "c1", approvals: [] },
    { id: "c1", approvals: [{ approvalId: 1 }] },
    { approvals: [{ approvalId: "a1", approved: true }] },
  ])("rejects a malformed decision body %#", async (body) => {
    const s = setup();
    const response = await s.durable.respond(post(body), s.context);

    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_BAD_REQUEST",
    });
    expect(names(s.calls)).not.toContain("decideAll");
  });

  it("answers not durable for approvals of a run without a workflow", async () => {
    const s = setup({ decisions: notContinued("not_durable") });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_NOT_DURABLE",
    });
  });

  it("passes database errors on", async () => {
    const forbidden = dbError("forbidden", "not yours");

    for (const options of [{ decisions: forbidden }, { chat: forbidden }]) {
      const s = setup(options);

      const response = await s.durable.respond(
        post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
        s.context,
      );

      expect(response.status).toBeGreaterThanOrEqual(400);
    }
  });

  it("releases the new segment when the turn no longer waits", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("t1"));
    const s = setup();

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_NOT_WAITING",
    });
    expect(s.calls.find((call) => call.name === "release")?.args[0]).toEqual({
      chatId: "c1",
      streamId: "s2",
      status: "failed",
      error: expect.stringContaining("HookNotFoundError"),
    });
  });

  it("answers unexpected when the segment of a turn that is gone can't be released", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("t1"));
    const s = setup({ release: dbError("network", "down") });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_RESUME_FAILED",
    });
  });

  it("answers a failed resume that is not a missing hook as unexpected", async () => {
    api.resumeHook.mockRejectedValue(new Error("world down"));
    const s = setup();

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_RESUME_FAILED",
    });
    // The claim stays, so the same decision sent again resumes the turn.
    expect(names(s.calls)).not.toContain("release");
  });

  it("answers busy when another stream holds the chat", async () => {
    const s = setup({ decisions: notContinued("busy") });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ code: "AI_CHAT_BUSY" });
  });

  it("answers not waiting for a turn that already continued", async () => {
    const s = setup({ decisions: notContinued("continued") });

    const response = await s.durable.respond(
      post({ id: "c1", approvals: [{ approvalId: "a1", approved: true }] }),
      s.context,
    );

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_NOT_WAITING",
    });
  });
});

describe("durableChat prompt cache", () => {
  it("gives the turn the gateway session of the chat and the pinned tool order", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });

    const s = setup({
      promptCache: { toolOrder: ["search", "read"] },
      turn: { providerOptions: { gateway: { user: "user" } } },
    });

    await (await s.durable.respond(post({ id: "c1" }), s.context)).text();

    expect(api.start.mock.calls[0]?.[1]).toMatchObject([
      {
        providerOptions: {
          gateway: { user: "user", caching: "auto", sessionId: "chat:c1" },
        },
        toolOrder: ["search", "read"],
      },
    ]);
  });

  it("keeps the assistant's tool order when the route pins none", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });

    const s = setup({ turn: { toolOrder: ["read"] } });

    await (await s.durable.respond(post({ id: "c1" }), s.context)).text();

    expect(api.start.mock.calls[0]?.[1]).toMatchObject([
      { providerOptions: { gateway: {} }, toolOrder: ["read"] },
    ]);
  });
});

describe("durableChat steer", () => {
  it("hands the text to the running turn", async () => {
    api.resumeHook.mockResolvedValue(undefined);

    const s = setup({
      chat: record("c1", { activeRunId: "run1" }),
      runs: [run({ engine: "workflow", externalRunId: "wrun" })],
    });

    const response = await s.durable.steer("c1", "Use staging.", s.context);

    expect(response.status).toBe(204);
    expect(api.resumeHook).toHaveBeenCalledWith(
      "ai-chat-steer:wrun",
      "Use staging.",
    );
  });

  it("refuses an empty text", async () => {
    const s = setup();
    const response = await s.durable.steer("c1", "  ", s.context);

    expect(response.status).toBe(400);
    expect(api.resumeHook).not.toHaveBeenCalled();
  });

  it("answers not running for a chat without a run", async () => {
    const s = setup();
    const response = await s.durable.steer("c1", "Hi", s.context);

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_NOT_RUNNING",
    });
  });

  it("answers not running for a run that is not a workflow", async () => {
    const s = setup({
      chat: record("c1", { activeRunId: "run1" }),
      runs: [run({ engine: "stream", externalRunId: undefined })],
    });

    const response = await s.durable.steer("c1", "Hi", s.context);

    expect(response.status).toBe(409);
  });

  it("answers not running once the turn has ended", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("gone"));

    const s = setup({
      chat: record("c1", { activeRunId: "run1" }),
      runs: [run({ engine: "workflow", externalRunId: "wrun" })],
    });

    const response = await s.durable.steer("c1", "Hi", s.context);

    expect(response.status).toBe(409);
  });

  it("answers the database's error when the chat can't be read", async () => {
    const s = setup({ chat: dbError("not_found", "none") });
    const response = await s.durable.steer("c1", "Hi", s.context);

    expect(response.status).toBe(404);
  });
});

describe("durableChat resume", () => {
  it("reads the running segment from the World", async () => {
    api.getRun.mockReturnValue({
      getReadable: () =>
        Object.assign(readable(), { getTailIndex: async () => 4 }),
    });
    const s = setup({ chat: record("c1", { activeRunId: "run1" }) });

    const response = await s.durable.resume("c1", s.context, {
      startIndex: 2.7,
    });

    expect(response.headers.get(WORKFLOW_RUN_ID_HEADER)).toBe("wrun");
    expect(await response.text()).toContain('"delta":"Hi"');
    expect(names(s.calls)).toContain("runs.get");
  });

  it("counts a negative startIndex back from the newest UI chunk", async () => {
    api.getRun.mockReturnValue({
      getReadable: () =>
        Object.assign(readable(), { getTailIndex: async () => 4 }),
    });

    const s = setup({ chat: record("c1", { activeRunId: "run1" }) });

    const response = await s.durable.resume("c1", s.context, {
      startIndex: -2,
    });

    expect(response.headers.get(STREAM_TAIL_INDEX_HEADER)).toBe("4");

    const body = await response.text();

    // From UI chunk 3: the text end and the finish, not the delta before it.
    expect(body).toContain('"type":"text-end"');
    expect(body).not.toContain('"delta":"Hi"');
  });

  it("sends a client the same error chunks as the response that started the turn", async () => {
    const failing = [
      { type: "text-start", id: "t1" },
      { type: "text-delta", id: "t1", text: "Hi" },
      {
        type: "tool-error",
        toolCallId: "c1",
        toolName: "lookup",
        input: {},
        error: new Error("row 42 is locked"),
      },
      { type: "error", error: new Error("connection to db-7 refused") },
    ];

    const errors = (body: string): unknown[] =>
      body
        .split("\n\n")
        .filter((event) => event.startsWith("data: {"))
        .map((event) => JSON.parse(event.slice("data: ".length)) as object)
        .filter((chunk) => "error" in chunk);

    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({
      getReadable: () =>
        Object.assign(readable(failing), { getTailIndex: async () => 3 }),
    });

    const started = setup();

    const first = errors(
      await (
        await started.durable.respond(post({ id: "c1" }), started.context)
      ).text(),
    );

    await Promise.all(started.pending);

    const s = setup({ chat: record("c1", { activeRunId: "run1" }) });

    const resumed = errors(
      await (await s.durable.resume("c1", s.context)).text(),
    );

    // This file stubs the AI SDK's transform, so the parts arrive as the
    // transform gets them: with the error already turned into its text.
    expect(first).toEqual([
      expect.objectContaining({
        type: "tool-error",
        error: "An error occurred.",
      }),
      { type: "error", error: "An error occurred." },
    ]);
    expect(resumed).toEqual(first);
  });

  it("sends the tail header when it starts a turn", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });

    api.getRun.mockReturnValue({
      getReadable: () =>
        Object.assign(readable(), { getTailIndex: async () => 0 }),
    });

    const s = setup();

    const response = await s.durable.respond(post({ id: "c1" }), s.context);

    expect(response.headers.get(STREAM_TAIL_INDEX_HEADER)).toBe("0");

    await response.text();
  });

  it("falls back to the stream store when the World fails", async () => {
    api.start.mockResolvedValue({ runId: "wrun" });
    api.getRun.mockReturnValue({ getReadable: () => readable() });
    const s = setup({ runs: [run({ streamId: "id1" })] });

    const live = await (
      await s.durable.respond(post({ id: "c1" }), s.context)
    ).text();

    await Promise.all(s.pending);
    api.getRun.mockReturnValue({
      getReadable: () =>
        new ReadableStream({
          pull() {
            throw new Error("world down");
          },
        }),
    });

    const fromStore = await s.durable.resume("c1", s.context, {
      signal: new AbortController().signal,
    });

    expect(fromStore.status).toBe(200);
    expect(await fromStore.text()).toBe(live);

    api.getRun.mockImplementation(() => {
      throw new Error("no run");
    });
    const again = await s.durable.resume("c1", s.context);

    expect(await again.text()).toBe(live);
  });

  it("cancels the World's stream when the request aborts", async () => {
    let cancelled: unknown;
    api.getRun.mockReturnValue({
      getReadable: () =>
        Object.assign(
          new ReadableStream({
            start(controller) {
              controller.enqueue(CHUNKS[0]);
            },
            cancel(reason) {
              cancelled = reason;
            },
          }),
          { getTailIndex: async () => -1 },
        ),
    });
    const s = setup({ chat: record("c1", { activeRunId: "run1" }) });
    const abort = new AbortController();

    const response = await s.durable.resume("c1", s.context, {
      signal: abort.signal,
    });

    const reader = response.body!.getReader();
    await reader.read();
    abort.abort("client left");
    await vi.waitFor(() => {
      expect(cancelled).toBe("client left");
    });
    let reads = 0;

    while (!(await reader.read()).done) {
      reads += 1;
    }

    expect(reads).toBeLessThan(3);
  });

  it("answers 204 when the chat has no durable segment", async () => {
    expect(
      (
        await setup({ chat: dbError("not_found", "no chat") }).durable.resume(
          "c1",
          setup().context,
        )
      ).status,
    ).toBe(204);

    const none = setup({ runs: [] });

    expect((await none.durable.resume("c1", none.context)).status).toBe(204);

    const noStream = setup({ runs: [run({ streamId: undefined })] });

    expect((await noStream.durable.resume("c1", noStream.context)).status).toBe(
      204,
    );

    const plain = setup({ runs: [run({ engine: "ai-sdk" })] });

    expect((await plain.durable.resume("c1", plain.context)).status).toBe(204);
  });

  it("passes database errors on", async () => {
    const s = setup({ chat: dbError("forbidden", "not yours") });

    expect((await s.durable.resume("c1", s.context)).status).toBe(403);

    const active = setup({
      chat: record("c1", { activeRunId: "r" }),
      runs: [],
    });

    expect((await active.durable.resume("c1", active.context)).status).toBe(
      404,
    );
  });
});

describe("durableChat stop", () => {
  it("stops the turn through its stop hook", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    const s = setup({ stopped: { streamId: "s1", runId: "run1" } });

    expect((await s.durable.stop("c1", s.context)).status).toBe(204);
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-stop:wrun", {});
    expect(names(s.calls)).not.toContain("release");
  });

  it("cancels the run and releases the segment without a hook", async () => {
    api.resumeHook.mockRejectedValue(new Error("hook gone"));
    const cancel = vi.fn(async () => undefined);
    api.getRun.mockReturnValue({ cancel });
    const s = setup({ stopped: { streamId: "s1", runId: "run1" } });

    expect((await s.durable.stop("c1", s.context)).status).toBe(204);
    expect(cancel).toHaveBeenCalledOnce();
    expect(s.calls.find((call) => call.name === "release")?.args[0]).toEqual({
      chatId: "c1",
      streamId: "s1",
      status: "cancelled",
    });
  });

  it("releases the segment and answers 500 when the run can't be cancelled", async () => {
    api.resumeHook.mockRejectedValue(new Error("hook gone"));
    api.getRun.mockReturnValue({
      cancel: vi.fn(async () => {
        throw new Error("world down");
      }),
    });
    const s = setup({ stopped: { streamId: "s1", runId: "run1" } });
    const response = await s.durable.stop("c1", s.context);

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_STOP_FAILED",
    });
    expect(s.calls.find((call) => call.name === "release")?.args[0]).toEqual({
      chatId: "c1",
      streamId: "s1",
      status: "cancelled",
    });
  });

  it("stops a turn that waits on approvals", async () => {
    api.resumeHook.mockResolvedValue(undefined);

    const s = setup({
      approvals: [
        approval({ approvalId: "a0", runId: "run0" }),
        approval({ approvalId: "a1", decision: "pending" }),
      ],
    });

    expect((await s.durable.stop("c1", s.context)).status).toBe(204);
    expect(s.calls.find((call) => call.name === "list")?.args[0]).toEqual({
      chatId: "c1",
    });
    expect(s.calls.find((call) => call.name === "runs.get")?.args[0]).toBe(
      "run1",
    );
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-stop:wrun", {});
    expect(names(s.calls)).not.toContain("release");
  });

  it("answers 204 when the waiting turn is already gone", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("gone"));
    const s = setup({ approvals: [approval({ decision: "pending" })] });

    expect((await s.durable.stop("c1", s.context)).status).toBe(204);
  });

  it("answers 500 when the waiting turn can't be reached", async () => {
    api.resumeHook.mockRejectedValue(new Error("world down"));
    const s = setup({ approvals: [approval({ decision: "pending" })] });
    const response = await s.durable.stop("c1", s.context);

    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({
      code: "AI_CHAT_STOP_FAILED",
    });
  });

  it.each([
    ["an in-process run", [run({ engine: "ai-sdk" })]],
    ["a run without a workflow", [run({ externalRunId: undefined })]],
  ])("leaves approvals of %s alone", async (_, runs) => {
    const s = setup({ approvals: [approval({ decision: "pending" })], runs });

    expect((await s.durable.stop("c1", s.context)).status).toBe(204);
    expect(api.resumeHook).not.toHaveBeenCalled();
  });

  it("does nothing when no durable answer runs", async () => {
    const idle = setup();

    expect((await idle.durable.stop("c1", idle.context)).status).toBe(204);
    expect(api.resumeHook).not.toHaveBeenCalled();

    const unowned = setup({ approvals: [approval({ runId: undefined })] });

    expect((await unowned.durable.stop("c1", unowned.context)).status).toBe(
      204,
    );

    const plain = setup({
      stopped: { streamId: "s1", runId: "run1" },
      runs: [run({ externalRunId: undefined })],
    });

    expect((await plain.durable.stop("c1", plain.context)).status).toBe(204);
    expect(api.resumeHook).not.toHaveBeenCalled();

    const missing = setup({
      stopped: { streamId: "s1", runId: "run1" },
      runs: [],
    });

    expect((await missing.durable.stop("c1", missing.context)).status).toBe(
      404,
    );
  });
});

describe("durableChat decide", () => {
  it("continues the turn once nothing is pending", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    const s = setup();

    const response = await s.durable.decide(
      "c1",
      [{ approvalId: "a1", approved: true }],
      s.context,
    );

    expect(await response.json()).toEqual({ continued: true, streamId: "s2" });
  });

  it("reports a turn that still waits", async () => {
    const s = setup({ decisions: notContinued("pending") });

    const response = await s.durable.decide(
      "c1",
      [{ approvalId: "a1", approved: false, reason: "no" }],
      s.context,
    );

    expect(await response.json()).toEqual({ continued: false });
  });

  it("rejects an empty decision list and passes errors on", async () => {
    const s = setup({ decisions: dbError("forbidden", "not yours") });

    expect((await s.durable.decide("c1", [], s.context)).status).toBe(400);
    expect(
      (
        await s.durable.decide(
          "c1",
          [{ approvalId: "a1", approved: true }],
          s.context,
        )
      ).status,
    ).toBe(403);
  });
});

describe("continueDurableTurn", () => {
  it("resumes the turn of an approval decided elsewhere", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    const s = setup();

    expect(await continueDurableTurn(s.chats, { approvalId: "a1" })).toEqual({
      continued: true,
      streamId: "s2",
      workflowRunId: "wrun",
    });
    expect(s.calls.map((call) => [call.name, call.args[0]])).toEqual([
      ["continueTurn", { approvalId: "a1" }],
    ]);
    expect(api.resumeHook).toHaveBeenCalledWith("ai-chat-turn:wrun", {
      streamId: "s2",
      runId: "run2",
    });
  });

  it("resumes again for an event that is delivered twice", async () => {
    api.resumeHook.mockResolvedValue(undefined);
    const s = setup({ continuation: { ...CLAIMED, resumed: true } });

    expect(await continueDurableTurn(s.chats, { approvalId: "a1" })).toEqual({
      continued: true,
      streamId: "s2",
      workflowRunId: "wrun",
    });
    expect(api.resumeHook).toHaveBeenCalledOnce();
  });

  it.each(["pending", "not_durable", "continued", "busy"] as const)(
    "does nothing for a turn that is %s",
    async (reason) => {
      const s = setup({ continuation: notContinued(reason) });

      expect(await continueDurableTurn(s.chats, { approvalId: "a1" })).toEqual({
        continued: false,
        reason,
      });
      expect(api.resumeHook).not.toHaveBeenCalled();
    },
  );

  it("does nothing for an event without an approval", async () => {
    const s = setup();

    expect(await continueDurableTurn(s.chats, {})).toEqual({
      continued: false,
      reason: "not_durable",
    });
    expect(s.calls).toEqual([]);
  });

  it("releases the segment of a turn that no longer waits", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("gone"));
    const s = setup();

    expect(await continueDurableTurn(s.chats, { approvalId: "a1" })).toEqual({
      continued: false,
      reason: "not_waiting",
    });
    expect(
      s.calls.find((call) => call.name === "release")?.args[0],
    ).toMatchObject({ chatId: "c1", streamId: "s2", status: "failed" });
  });

  it("throws when the segment of a turn that is gone can't be released", async () => {
    api.resumeHook.mockRejectedValue(new HookNotFoundError("gone"));
    const s = setup({ release: dbError("network", "down") });

    await expect(
      continueDurableTurn(s.chats, { approvalId: "a1" }),
    ).rejects.toThrow("down");
  });

  it("throws what a redelivery can fix", async () => {
    api.resumeHook.mockRejectedValue(new Error("world down"));
    const s = setup();

    await expect(
      continueDurableTurn(s.chats, { approvalId: "a1" }),
    ).rejects.toThrow("world down");
    expect(names(s.calls)).not.toContain("release");

    const offline = setup({ continuation: dbError("network", "offline") });

    await expect(
      continueDurableTurn(offline.chats, { approvalId: "a1" }),
    ).rejects.toThrow("offline");
  });

  it("cancels the workflow run the claim took the chat over from", async () => {
    const cancel = vi.fn(async () => undefined);

    api.resumeHook.mockResolvedValue(undefined);
    api.getRun.mockReturnValue({ cancel });
    const s = setup({ continuation: { ...CLAIMED, displaced: DISPLACED } });

    await continueDurableTurn(s.chats, { approvalId: "a1" });

    expect(api.getRun).toHaveBeenCalledWith("wold");
    expect(cancel).toHaveBeenCalledOnce();
  });
});
