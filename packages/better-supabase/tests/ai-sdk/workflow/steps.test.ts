import { describe, expect, it, vi } from "vitest";
import { FatalError, RetryableError } from "workflow";

import type { AiChat } from "../../../src/blocks/ai-chat/index.ts";

import { AI_SDK_UI_FORMAT } from "../../../src/ai-sdk/index.ts";
import {
  durableStepError,
  aiChatTurnStore,
  runDurableStep,
} from "../../../src/ai-sdk/workflow/index.ts";
import { DbException } from "../../../src/core/db-exception.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";

const result = <T>(value: T) => AsyncResult.from(async () => ok(value));

function fakeChats(failSave = false) {
  const calls: { name: string; args: unknown[] }[] = [];

  const record =
    <T>(name: string, value: T) =>
    (...args: unknown[]) => {
      calls.push({ name, args });

      return result(value);
    };

  const api = {
    messages: {
      saveAssistant: (...args: unknown[]) => {
        calls.push({ name: "saveAssistant", args });

        return failSave
          ? AsyncResult.from(async () => err(dbError("unexpected", "down")))
          : result({ messageId: "m1", parentId: "u1", created: true });
      },
    },
    approvals: {
      request: record("request", {}),
      list: record("list", [
        { approvalId: "a1", decision: "approved", reason: undefined },
        { approvalId: "a2", decision: "denied", reason: "no" },
        { approvalId: "a3", decision: "pending", reason: undefined },
      ]),
    },
    runs: { release: record("release", true) },
  };

  // SAFETY: the fake implements the calls the steps make.
  return { chats: api as unknown as AiChat, calls };
}

const message = {
  id: "m1",
  role: "assistant" as const,
  parts: [{ type: "text" as const, text: "Hi", state: "done" as const }],
};

describe("durable steps", () => {
  it("saves the answer with its AI SDK form", async () => {
    const { chats, calls } = fakeChats();
    await runDurableStep(chats, "save", {
      threadId: "c1",
      message,
      parentId: "u1",
      model: "openai/gpt-5",
      runId: "run1",
      status: "complete",
    });

    expect(calls[0]).toEqual({
      name: "saveAssistant",
      args: [
        {
          chatId: "c1",
          message,
          options: {
            parentId: "u1",
            status: "complete",
            model: "openai/gpt-5",
            format: AI_SDK_UI_FORMAT,
            native: {
              id: "m1",
              role: "assistant",
              parts: [{ type: "text", text: "Hi", state: "done" }],
            },
            runId: "run1",
          },
        },
      ],
    });
  });

  it("throws on a database error so the step retries", async () => {
    const { chats } = fakeChats(true);

    await expect(
      runDurableStep(chats, "save", {
        threadId: "c1",
        message,
        parentId: "u1",
        model: "openai/gpt-5",
        runId: "run1",
        status: "complete",
      }),
    ).rejects.toMatchObject({ kind: "unexpected" });
  });

  it("records each approval request", async () => {
    const { chats, calls } = fakeChats();
    await aiChatTurnStore(chats).requestApprovals({
      threadId: "c1",
      runId: "run1",
      messageId: "m1",
      requests: [
        { approvalId: "a1", toolCallId: "t1", toolName: "rm", input: {} },
        {
          approvalId: "a2",
          toolCallId: "t2",
          toolName: "rm",
          input: { p: 1 },
          signature: "sig",
        },
      ],
    });

    expect(calls.map((call) => call.args)).toEqual([
      [
        {
          chatId: "c1",
          request: {
            approvalId: "a1",
            tool: "rm",
            toolCallId: "t1",
            input: {},
            runId: "run1",
            messageId: "m1",
          },
        },
      ],
      [
        {
          chatId: "c1",
          request: {
            approvalId: "a2",
            tool: "rm",
            toolCallId: "t2",
            input: { p: 1 },
            runId: "run1",
            messageId: "m1",
            signature: "sig",
          },
        },
      ],
    ]);
  });

  it("reads back only decided approvals", async () => {
    const { chats, calls } = fakeChats();

    await expect(
      runDurableStep(chats, "decisions", {
        threadId: "c1",
        approvalIds: ["a1", "a2", "a3"],
      }),
    ).resolves.toEqual([
      { approvalId: "a1", approved: true },
      { approvalId: "a2", approved: false, reason: "no" },
    ]);
    expect(calls[0]?.args).toEqual([
      { chatId: "c1", approvalIds: ["a1", "a2", "a3"] },
    ]);
  });

  it("denies the approvals that are still pending", async () => {
    const rows: {
      approvalId: string;
      decision: string;
      reason: string | undefined;
    }[] = [
      { approvalId: "a1", decision: "approved", reason: undefined },
      { approvalId: "a2", decision: "pending", reason: undefined },
      { approvalId: "a3", decision: "pending", reason: undefined },
    ];

    const decided: unknown[] = [];

    const chats = {
      approvals: {
        list: (query: unknown) => {
          decided.push(["list", query]);

          return result(rows.map((row) => ({ ...row })));
        },
        decide: (input: {
          approvalId: string;
          approved: boolean;
          reason: string;
        }) => {
          decided.push(["decide", input]);

          // Someone else decided a3 between the read and the denial.
          if (input.approvalId === "a3") {
            rows[2] = {
              approvalId: "a3",
              decision: "approved",
              reason: undefined,
            };

            return AsyncResult.from(async () =>
              err(
                dbError("raised", "Approval a3 was already approved", {
                  code: "P0001",
                  hint: "AI_APPROVAL_DECIDED",
                }),
              ),
            );
          }

          rows[1] = {
            approvalId: "a2",
            decision: "denied",
            reason: input.reason,
          };

          return result(rows[1]);
        },
      },
    };

    const out = await runDurableStep(
      // SAFETY: the fake implements the calls the step makes.
      chats as unknown as AiChat,
      "expire",
      { threadId: "c1", approvalIds: ["a1", "a2", "a3"], reason: "expired" },
    );

    expect(decided).toEqual([
      ["list", { chatId: "c1", approvalIds: ["a1", "a2", "a3"] }],
      ["decide", { approvalId: "a2", approved: false, reason: "expired" }],
      ["decide", { approvalId: "a3", approved: false, reason: "expired" }],
      ["list", { chatId: "c1", approvalIds: ["a1", "a2", "a3"] }],
    ]);
    expect(out).toEqual([
      { approvalId: "a1", approved: true },
      { approvalId: "a2", approved: false, reason: "expired" },
      { approvalId: "a3", approved: true },
    ]);
  });

  it("retries a denial the database could not take", async () => {
    const chats = {
      approvals: {
        list: () =>
          result([
            { approvalId: "a1", decision: "pending", reason: undefined },
          ]),
        decide: () =>
          AsyncResult.from(async () => err(dbError("network", "offline"))),
      },
    };

    await expect(
      runDurableStep(
        // SAFETY: the fake implements the calls the step makes.
        chats as unknown as AiChat,
        "expire",
        { threadId: "c1", approvalIds: ["a1"], reason: "stopped" },
      ),
    ).rejects.toThrow("offline");
  });

  it("releases the segment and backfills a missing cost", async () => {
    const { chats, calls } = fakeChats();
    const enqueueCostBackfill = vi.fn(async () => undefined);
    await runDurableStep(
      chats,
      "release",
      {
        threadId: "c1",
        streamId: "s1",
        runId: "run1",
        organizationId: "org",
        status: "completed",
        usage: {
          inputTokens: 1,
          outputTokens: 2,
          totalTokens: 3,
          cacheReadTokens: 0,
          cacheWriteTokens: 0,
          reasoningTokens: 0,
          provider: undefined,
          responseModel: undefined,
          finishReason: undefined,
          generationId: "gen_2",
          generationIds: ["gen_1", "gen_2"],
          costMicroUsd: undefined,
        },
      },
      { enqueueCostBackfill },
    );

    expect(calls[0]?.args).toEqual([
      {
        chatId: "c1",
        streamId: "s1",
        status: "completed",
        usage: {
          inputTokens: 1,
          outputTokens: 2,
          totalTokens: 3,
          cacheReadTokens: 0,
          cacheWriteTokens: 0,
          reasoningTokens: 0,
          generationIds: ["gen_1", "gen_2"],
        },
        generationId: "gen_2",
      },
    ]);
    expect(enqueueCostBackfill).toHaveBeenCalledExactlyOnceWith({
      generationIds: ["gen_1", "gen_2"],
      runId: "run1",
      organizationId: "org",
    });
  });

  it("releases with an error and no backfill without a generation", async () => {
    const { chats, calls } = fakeChats();
    const enqueueCostBackfill = vi.fn(async () => undefined);
    await aiChatTurnStore(chats, { enqueueCostBackfill }).release({
      threadId: "c1",
      streamId: "s1",
      organizationId: "org",
      status: "failed",
      error: "down",
    });

    expect(calls[0]?.args[0]).toMatchObject({
      status: "failed",
      error: "down",
    });
    expect(enqueueCostBackfill).not.toHaveBeenCalled();
  });
});

describe("durableStepError", () => {
  it("makes permanent failures fatal", () => {
    for (const kind of ["forbidden", "not_found", "conflict"] as const) {
      expect(
        durableStepError(new DbException(dbError(kind, "no"))),
      ).toBeInstanceOf(FatalError);
    }
  });

  it("retries rate limits after retryAfter", () => {
    const mapped = durableStepError(
      new DbException(dbError("rate_limited", "slow", { retryAfter: 3 })),
    );

    expect(mapped).toBeInstanceOf(RetryableError);
    expect((mapped as RetryableError).retryAfter.getTime()).toBeGreaterThan(
      Date.now() + 2000,
    );
  });

  it("leaves other errors to the default retries", () => {
    const network = new DbException(dbError("network", "down"));

    expect(durableStepError(network)).toBe(network);

    const plain = new Error("x");

    expect(durableStepError(plain)).toBe(plain);
  });

  it("maps a failing step", async () => {
    const chats = {
      messages: {
        saveAssistant: () =>
          AsyncResult.from(async () => err(dbError("forbidden", "no"))),
      },
    } as unknown as AiChat;

    await expect(
      runDurableStep(chats, "save", {
        chatId: "c",
        message: { id: "m", role: "assistant", parts: [] },
        parentId: "u",
        status: "completed",
        model: "x",
        runId: "r",
      } as never),
    ).rejects.toBeInstanceOf(FatalError);
  });
});
