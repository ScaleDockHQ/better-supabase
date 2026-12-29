import type { UIMessage } from "ai";

import { APICallError, isStepCount, jsonSchema, streamText, tool } from "ai";
import { convertArrayToReadableStream, MockLanguageModelV4 } from "ai/test";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import type { AssistantOptions } from "../../../src/ai-sdk/chat/index.ts";
import type {
  GatewayBudget,
  GatewayBudgetDecision,
} from "../../../src/ai-sdk/index.ts";
import type { GatewayStep } from "./fakes.ts";

import { assistantMetadata } from "../../../src/ai-sdk/chat/index.ts";
import { AI_SDK_UI_FORMAT, fromUIMessage } from "../../../src/ai-sdk/index.ts";
import { isRecord } from "../../../src/core/block-helpers.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import {
  fakeChats,
  loopModel,
  mockModel,
  post,
  record,
  setup,
  userMessage,
} from "./fakes.ts";

describe("createAssistant", () => {
  it("stores the turn, streams the answer and records its usage", async () => {
    const enqueueCostBackfill = vi.fn(async () => undefined);
    const onFinish = vi.fn();

    const { assistant, context, fake, pending, run } = setup({
      enqueueCostBackfill,
      onFinish,
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(200);
    expect(response.headers.get("x-vercel-ai-ui-message-stream")).toBe("v1");

    const body = await response.text();

    expect(body).toContain('"delta":"Hello there"');
    expect(body).toContain("data: [DONE]");

    await Promise.all(pending);

    expect(run).toHaveBeenCalledOnce();

    const args = run.mock.calls[0]?.[0];

    expect(args?.model).toBe("openai/gpt-5");
    expect(args?.providerOptions).toEqual({
      gateway: { user: "user", tags: ["org:org", "chat:c1", "feature:chat"] },
    });
    expect(args?.messages).toEqual([
      { role: "user", content: [{ type: "text", text: "Hi" }] },
    ]);
    expect(fake.saved).toEqual([
      {
        chatId: "c1",
        message: {
          id: "id2",
          role: "assistant",
          parts: [
            { type: "step", boundary: "start" },
            { type: "text", text: "Hello there", state: "done" },
          ],
        },
        opts: expect.objectContaining({
          parentId: "u1",
          status: "complete",
          model: "openai/gpt-5",
          format: AI_SDK_UI_FORMAT,
          runId: "run1",
        }),
      },
    ]);
    expect(fake.released).toEqual([
      {
        chatId: "c1",
        streamId: "id1",
        opts: {
          status: "completed",
          usage: {
            inputTokens: 7,
            outputTokens: 3,
            totalTokens: 10,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            reasoningTokens: 0,
            provider: "mock-provider",
            responseModel: "mock-model-id",
            finishReason: "stop",
            generationIds: ["gen_1"],
          },
          generationId: "gen_1",
        },
      },
    ]);
    expect(enqueueCostBackfill).toHaveBeenCalledWith({
      generationIds: ["gen_1"],
      runId: "run1",
      organizationId: "org",
    });
    expect(onFinish).toHaveBeenCalledWith(
      expect.objectContaining({ status: "completed", model: "openai/gpt-5" }),
    );
  });

  describe("a tool loop of several steps", () => {
    const lookup = tool({
      inputSchema: jsonSchema<Record<string, never>>({
        type: "object",
        properties: {},
      }),
      execute: async () => "42",
    });

    const loop = (steps: readonly GatewayStep[]): AssistantOptions["run"] => {
      const model = loopModel(steps);

      return (args) =>
        streamText({
          model,
          messages: args.messages,
          tools: { lookup },
          stopWhen: isStepCount(steps.length),
        });
    };

    it("stores the cost of every step together and every generation id", async () => {
      const enqueueCostBackfill = vi.fn(async () => undefined);
      const onFinish = vi.fn();

      const { assistant, context, fake, pending } = setup({
        enqueueCostBackfill,
        onFinish,
        run: loop([
          { generationId: "gen_1", cost: "0.001", marketCost: "0.002" },
          { generationId: "gen_2", cost: "0.002", marketCost: "0.003" },
          { generationId: "gen_3", cost: "0.003", marketCost: "0.004" },
        ]),
      });

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      );

      await response.text();
      await Promise.all(pending);

      expect(fake.released).toEqual([
        {
          chatId: "c1",
          streamId: "id1",
          opts: {
            status: "completed",
            usage: expect.objectContaining({
              inputTokens: 30,
              outputTokens: 12,
              cacheReadTokens: 15,
              cacheWriteTokens: 3,
              reasoningTokens: 3,
              generationIds: ["gen_1", "gen_2", "gen_3"],
            }),
            generationId: "gen_3",
            costMicroUsd: 6000,
          },
        },
      ]);
      expect(enqueueCostBackfill).not.toHaveBeenCalled();
      expect(onFinish).toHaveBeenCalledWith(
        expect.objectContaining({
          usage: expect.objectContaining({
            costMicroUsd: 6000,
            generationIds: ["gen_1", "gen_2", "gen_3"],
          }),
        }),
      );
    });

    it("backfills every generation of the run while one cost is missing", async () => {
      const enqueueCostBackfill = vi.fn(async () => undefined);

      const { assistant, context, fake, pending } = setup({
        enqueueCostBackfill,
        run: loop([
          { generationId: "gen_1", cost: "0.001" },
          { generationId: "gen_2" },
        ]),
      });

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      );

      await response.text();
      await Promise.all(pending);

      expect(fake.released).toMatchObject([
        { opts: { status: "completed", generationId: "gen_2" } },
      ]);
      expect(fake.released).not.toMatchObject([
        { opts: { costMicroUsd: expect.anything() } },
      ]);
      expect(enqueueCostBackfill).toHaveBeenCalledExactlyOnceWith({
        generationIds: ["gen_1", "gen_2"],
        runId: "run1",
        organizationId: "org",
      });
    });
  });

  it("replays the stored stream and answers 204 when nothing runs", async () => {
    const { assistant, context, fake, pending } = setup();

    const first = await assistant.respond(
      post({ id: "c1", messages: [userMessage()] }),
      context,
    );

    const live = await first.text();
    await Promise.all(pending);
    const replay = await assistant.resume("c1", context);

    expect(replay.status).toBe(200);
    expect(await replay.text()).toBe(live);

    const chat = fake.raw.get("c1");

    if (chat) {
      fake.raw.set("c1", { ...chat, activeStreamId: undefined });
    }

    expect((await assistant.resume("c1", context)).status).toBe(204);
    expect((await assistant.resume("nope", context)).status).toBe(204);

    const done = await assistant.resume("c1", context, { fromIdx: 0 });

    expect(done.status).toBe(204);
  });

  it("resumes past the end with 204 and passes the signal", async () => {
    const { assistant, context, pending } = setup();

    const first = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    await first.text();
    await Promise.all(pending);

    const after = await assistant.resume("c1", context, {
      fromIdx: 10_000,
      signal: new AbortController().signal,
    });

    expect(after.status).toBe(204);
  });

  it("sends the history it has, with the stored native answer", async () => {
    const { assistant, context, fake, pending, run } = setup();
    await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();
    await Promise.all(pending);
    await (
      await assistant.respond(
        post({ id: "c1", message: userMessage("u2", "Again") }),
        context,
      )
    ).text();
    await Promise.all(pending);

    expect(run.mock.calls[1]?.[0].uiMessages.map((m) => m.id)).toEqual([
      "u1",
      "id2",
      "u2",
    ]);
    expect(fake.tree.at(-1)?.native).toMatchObject({ id: "id4" });
  });

  it("regenerates from the user's message", async () => {
    const { assistant, context, fake, pending } = setup();
    await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();
    await Promise.all(pending);

    const response = await assistant.respond(
      post({
        id: "c1",
        message: userMessage(),
        trigger: "regenerate-message",
        messageId: "id2",
      }),
      context,
    );

    await response.text();
    await Promise.all(pending);

    expect(fake.saved).toHaveLength(2);
  });

  it("rejects bad requests", async () => {
    const { assistant, context } = setup();

    const status = async (body: unknown) =>
      (await assistant.respond(post(body), context)).status;

    expect(await status("{")).toBe(400);
    expect(await status([])).toBe(400);
    expect(await status({ id: "" })).toBe(400);
    expect(
      await status({
        id: "c",
        message: { id: "a", role: "assistant", parts: [] },
      }),
    ).toBe(400);
    expect(
      await status({ id: "c", message: userMessage(), trigger: "other" }),
    ).toBe(400);
  });

  it("checks the model against the catalog", async () => {
    const fake = fakeChats({ models: ["anthropic/claude", "openai/gpt-5"] });
    const { assistant, context, pending, run } = setup({}, fake);

    const refused = await assistant.respond(
      post({ id: "c1", message: userMessage(), model: "x/unknown" }),
      context,
    );

    expect(refused.status).toBe(403);

    await (
      await assistant.respond(
        post({ id: "c2", message: userMessage(), model: "anthropic/claude" }),
        context,
      )
    ).text();
    await Promise.all(pending);

    expect(run.mock.calls[0]?.[0].model).toBe("anthropic/claude");

    const other = fakeChats({ models: ["anthropic/claude"] });
    const second = setup({}, other);
    await (
      await second.assistant.respond(
        post({ id: "c3", message: userMessage() }),
        second.context,
      )
    ).text();

    expect(second.run.mock.calls[0]?.[0].model).toBe("anthropic/claude");
  });

  it("uses the chat's model when it is allowed", async () => {
    const fake = fakeChats({ models: ["a/one", "a/two"] });
    fake.raw.set("c1", record("c1", { model: "a/two" }));
    const { assistant, context, run } = setup({ defaultModel: "a/one" }, fake);
    await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();

    expect(run.mock.calls[0]?.[0].model).toBe("a/two");

    const empty = fakeChats({ models: [] });
    empty.raw.set("c9", record("c9", { model: "z/any" }));
    const free = setup({}, empty);
    await (
      await free.assistant.respond(
        post({ id: "c9", message: userMessage() }),
        free.context,
      )
    ).text();

    expect(free.run.mock.calls[0]?.[0].model).toBe("z/any");
  });

  it("falls back to the first allowed model", async () => {
    const fake = fakeChats({ models: ["a/only"] });
    const { assistant, context, run } = setup({ defaultModel: "b/gone" }, fake);
    await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();

    expect(run.mock.calls[0]?.[0].model).toBe("a/only");
  });

  it("reports a release the database refused", async () => {
    const down = dbError("network", "down");
    const onStoreError = vi.fn();

    const { assistant, context, pending } = setup(
      { onStoreError },
      fakeChats({ failAt: { call: "release", error: down } }),
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    await response.text();
    await Promise.all(pending);

    expect(response.status).toBe(200);
    expect(onStoreError.mock.calls).toEqual([[down, "release"]]);
  });

  it("drops a throw of onStoreError", async () => {
    const { assistant, context, pending } = setup(
      {
        onStoreError: () => {
          throw new Error("logger down");
        },
      },
      fakeChats({
        failAt: { call: "release", error: dbError("network", "down") },
      }),
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    await response.text();

    await expect(Promise.all(pending)).resolves.toBeDefined();
  });

  it("still blocks a message whose moderation record failed, and reports it", async () => {
    const down = dbError("network", "down");
    const onStoreError = vi.fn();

    const { assistant, context, fake, run } = setup(
      {
        onStoreError,
        moderate: () => Promise.resolve({ action: "block", category: "pii" }),
      },
      fakeChats({ failAt: { call: "record", error: down } }),
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(403);
    expect(await response.json()).toMatchObject({
      code: "AI_MODERATION_BLOCKED",
    });
    expect(onStoreError.mock.calls).toEqual([[down, "moderation"]]);
    expect(fake.appended).toEqual([]);
    expect(run).not.toHaveBeenCalled();
  });

  it("stops a flagged turn whose moderation record failed", async () => {
    const down = dbError("network", "down");

    const { assistant, context, fake, run } = setup(
      { moderate: () => Promise.resolve({ action: "flag", category: "tone" }) },
      fakeChats({ failAt: { call: "record", error: down } }),
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(503);
    expect(fake.claims).toEqual([]);
    expect(fake.appended).toEqual([]);
    expect(run).not.toHaveBeenCalled();
  });

  it("blocks and records moderated messages", async () => {
    const moderate = vi
      .fn<NonNullable<AssistantOptions["moderate"]>>()
      .mockResolvedValueOnce({ action: "block", category: "pii", score: 0.9 })
      .mockResolvedValueOnce({ action: "flag", category: "tone" })
      .mockResolvedValueOnce({ action: "allow", category: "none" });

    const { assistant, context, fake } = setup({ moderate });

    const blocked = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(blocked.status).toBe(403);
    expect(await blocked.json()).toMatchObject({
      code: "AI_MODERATION_BLOCKED",
    });

    const flagged = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(flagged.status).toBe(200);

    await flagged.text();

    const allowed = await assistant.respond(
      post({ id: "c1", message: userMessage("u2") }),
      context,
    );

    await allowed.text();

    expect(fake.moderated).toEqual([
      expect.objectContaining({ action: "block", score: 0.9, stage: "input" }),
      expect.objectContaining({ action: "flag", category: "tone" }),
    ]);
  });

  it("answers 429 when the quota is used up", async () => {
    const { assistant, context, run } = setup({
      quota: async () =>
        dbError("quota_exceeded", "used up", { meter: "ai", retryAfter: 9 }),
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("9");
    expect(run).not.toHaveBeenCalled();

    const open = setup({ quota: async () => undefined });

    expect(
      (
        await open.assistant.respond(
          post({ id: "c1", message: userMessage() }),
          open.context,
        )
      ).status,
    ).toBe(200);
  });

  it("answers with the cheaper model the budget chose and says so", async () => {
    const downgrade = {
      from: "openai/gpt-5",
      to: "openai/gpt-5-mini",
      atBps: 8000,
      usedBps: 8200,
      fallbacks: [],
    };

    const check = vi.fn<GatewayBudget["check"]>(
      (input) =>
        new AsyncResult(
          Promise.resolve(
            ok({
              organizationId: input.organizationId,
              usedMicroUsd: 820,
              limitMicroUsd: 1000,
              remainingMicroUsd: 180,
              resetsAt: Temporal.Instant.from("2026-11-01T00:00:00Z"),
              model: downgrade.to,
              downgrade,
            }),
          ),
        ),
    );

    const onFinish = vi.fn();

    const { assistant, context, pending, run } = setup({
      budget: { check },
      stream: assistantMetadata,
      onFinish,
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    const body = await response.text();
    await Promise.all(pending);

    expect(check.mock.calls[0]?.[0]).toMatchObject({
      organizationId: "org",
      model: expect.any(String),
    });
    expect(run.mock.calls[0]?.[0]).toMatchObject({
      model: downgrade.to,
      downgrade,
      providerOptions: {
        gateway: {
          tags: expect.arrayContaining(["downgraded-from:openai/gpt-5"]),
        },
      },
    });
    expect(onFinish.mock.calls[0]?.[0]).toMatchObject({
      model: downgrade.to,
      downgrade,
    });
    // The client can show it: the first chunk names both models.
    expect(body).toContain('"downgradedFrom":"openai/gpt-5"');
  });

  it("answers 429 when the budget is used up", async () => {
    const failing = (kind: "quota_exceeded" | "unexpected") =>
      setup({
        budget: {
          check: () =>
            new AsyncResult<GatewayBudgetDecision>(
              Promise.resolve(
                err(
                  kind === "quota_exceeded"
                    ? dbError(kind, "used up", { meter: "ai", retryAfter: 9 })
                    : dbError(kind, "no database"),
                ),
              ),
            ),
        },
      });

    const exceeded = failing("quota_exceeded");

    const response = await exceeded.assistant.respond(
      post({ id: "c1", message: userMessage() }),
      exceeded.context,
    );

    expect(response.status).toBe(429);
    expect(exceeded.run).not.toHaveBeenCalled();

    // An unknown standing never lets the call through.
    const broken = failing("unexpected");

    expect(
      (
        await broken.assistant.respond(
          post({ id: "c1", message: userMessage() }),
          broken.context,
        )
      ).status,
    ).toBe(500);
    expect(broken.run).not.toHaveBeenCalled();
  });

  it("runs a chat without a tenant and skips the quota", async () => {
    const quota = vi.fn(async () =>
      dbError("quota_exceeded", "used up", { meter: "ai" }),
    );

    const enqueueCostBackfill = vi.fn(async () => undefined);

    const { assistant, context, fake, pending, run } = setup({
      quota,
      enqueueCostBackfill,
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      { ...context, organizationId: null },
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    expect(quota).not.toHaveBeenCalled();
    expect(fake.raw.get("c1")?.organizationId).toBeUndefined();
    expect(run.mock.calls[0]?.[0].providerOptions).toEqual({
      gateway: { user: "user", tags: ["chat:c1", "feature:chat"] },
    });
    expect(enqueueCostBackfill).toHaveBeenCalledWith({
      generationIds: ["gen_1"],
      runId: "run1",
    });
    expect(fake.appended).toEqual([
      expect.objectContaining({ native: userMessage() }),
    ]);
  });

  it("claims the run before it stores the user's message", async () => {
    const { assistant, context, fake, pending } = setup();

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    await response.text();
    await Promise.all(pending);

    expect(fake.order).toEqual(["claim", "appendUser", "release"]);
  });

  it("answers 409 while another answer runs and stores no message", async () => {
    const fake = fakeChats({ claimed: false });
    const { assistant, context, run } = setup({}, fake);

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ code: "AI_CHAT_BUSY" });
    expect(fake.order).toEqual(["claim"]);
    expect(fake.appended).toEqual([]);
    expect(fake.tree).toEqual([]);
    expect(run).not.toHaveBeenCalled();
  });

  describe("stored history", () => {
    const lookup = tool({
      description: "Looks a record up",
      inputSchema: jsonSchema<{ id: string }>({ type: "object" }),
      execute: ({ id }) => ({ id, rows: ["a", "b", "c"] }),
      toModelOutput: ({ output }) => ({
        type: "text",
        value: `${output.rows.length} rows for ${output.id}`,
      }),
    });

    const seeded = () => {
      const fake = fakeChats();
      fake.raw.set("c1", record("c1", { leafId: "a1" }));
      fake.seed(fromUIMessage(userMessage("u0", "Look it up")), undefined);

      const answer: UIMessage = {
        id: "a1",
        role: "assistant",
        parts: [
          {
            type: "tool-lookup",
            toolCallId: "call1",
            state: "output-available",
            input: { id: "r1" },
            output: { id: "r1", rows: ["a", "b", "c"] },
          },
          { type: "text", text: "Found it." },
        ],
      };

      fake.seed(fromUIMessage(answer), "u0", {
        format: AI_SDK_UI_FORMAT,
        native: answer,
      });

      return fake;
    };

    const toolOutput = (messages: unknown): unknown => {
      const text = JSON.stringify(messages);
      const at = text.indexOf('"tool-result"');

      return at === -1 ? undefined : text.slice(at);
    };

    it("converts a stored tool result with the tool's toModelOutput", async () => {
      const { assistant, context, run, pending } = setup(
        { tools: { lookup } },
        seeded(),
      );

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage("u1", "And now?") }),
        context,
      );

      await response.text();
      await Promise.all(pending);

      const sent = toolOutput(run.mock.calls[0]?.[0].messages);

      expect(sent).toContain(
        '"output":{"type":"text","value":"3 rows for r1"}',
      );
      expect(sent).not.toContain('"rows"');
    });

    it("asks a tools function with the chat and the caller", async () => {
      const tools = vi.fn(() => Promise.resolve({ lookup }));
      const { assistant, context, run, pending } = setup({ tools }, seeded());

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage("u1", "And now?") }),
        context,
      );

      await response.text();
      await Promise.all(pending);

      expect(tools).toHaveBeenCalledExactlyOnceWith({
        chat: expect.objectContaining({ id: "c1" }),
        context,
      });
      expect(toolOutput(run.mock.calls[0]?.[0].messages)).toContain(
        "3 rows for r1",
      );
    });

    it("sends the stored output as JSON without the tools", async () => {
      const { assistant, context, run, pending } = setup({}, seeded());

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage("u1", "And now?") }),
        context,
      );

      await response.text();
      await Promise.all(pending);

      expect(toolOutput(run.mock.calls[0]?.[0].messages)).toContain('"rows"');
    });

    it("releases the claim when the tools can't be built", async () => {
      const { assistant, context, fake, run } = setup(
        { tools: () => Promise.reject(new Error("no tools")) },
        seeded(),
      );

      await expect(
        assistant.respond(
          post({ id: "c1", message: userMessage("u1", "And now?") }),
          context,
        ),
      ).rejects.toThrow("no tools");

      expect(fake.released).toEqual([
        {
          chatId: "c1",
          streamId: "id1",
          opts: { status: "failed", error: "no tools" },
        },
      ]);
      expect(run).not.toHaveBeenCalled();
    });
  });

  it("regenerates nothing while another answer runs", async () => {
    const fake = fakeChats({ claimed: false });
    fake.raw.set("c1", record("c1", { leafId: "a1" }));
    fake.seed(fromUIMessage(userMessage()), undefined);
    fake.seed(
      { id: "a1", role: "assistant", parts: [{ type: "text", text: "Old" }] },
      "u1",
    );

    const { assistant, context } = setup({}, fake);

    const response = await assistant.respond(
      post({
        id: "c1",
        message: userMessage(),
        trigger: "regenerate-message",
        messageId: "a1",
      }),
      context,
    );

    expect(response.status).toBe(409);
    expect(fake.appended).toEqual([]);
    expect(fake.tree.map((message) => message.id)).toEqual(["u1", "a1"]);
  });

  it("releases the claim when the user's message can't be stored", async () => {
    for (const call of ["appendUser", "path"] as const) {
      const fake = fakeChats({
        failAt: { call, error: dbError("forbidden", "no") },
      });

      const { assistant, context, run } = setup({}, fake);

      const response = await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      );

      expect([call, response.status]).toEqual([call, 403]);
      expect(fake.released).toEqual([
        {
          chatId: "c1",
          streamId: "id1",
          opts: { status: "failed", error: "no" },
        },
      ]);
      expect(run).not.toHaveBeenCalled();
    }
  });

  it("records who asked on the claimed run before the message is stored", async () => {
    const { assistant, context, fake, pending } = setup();

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      { ...context, actor: { kind: "service", id: "key1" } },
    );

    await response.text();
    await Promise.all(pending);

    expect(fake.updates).toEqual([
      { runId: "run1", patch: { actorKind: "service", actorId: "key1" } },
    ]);
  });

  it("releases the run when the model can't start", async () => {
    const { assistant, context, fake } = setup({
      run: () => {
        throw new Error("no key");
      },
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(500);
    expect(fake.released).toEqual([
      {
        chatId: "c1",
        streamId: "id1",
        opts: { status: "failed", error: "Error: no key" },
      },
    ]);
  });

  it("answers 500 when the run returns no stream", async () => {
    const { assistant, context, fake } = setup({ run: () => ({}) });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(500);
    expect(fake.released).toMatchObject([
      { opts: { status: "failed", error: "The run returned no stream." } },
    ]);
  });

  it("passes block errors through", async () => {
    const { assistant, context } = setup(
      {},
      fakeChats({ getError: dbError("forbidden", "no") }),
    );

    expect(
      (
        await assistant.respond(
          post({ id: "c1", message: userMessage() }),
          context,
        )
      ).status,
    ).toBe(403);
    expect((await assistant.resume("c1", context)).status).toBe(403);
  });

  it("passes errors from each block call through", async () => {
    for (const call of ["allowed", "appendUser", "path", "claim"] as const) {
      const { assistant, context } = setup(
        {},
        fakeChats({
          models: ["openai/gpt-5"],
          failAt: { call, error: dbError("forbidden", "no") },
        }),
      );

      const created = await assistant.respond(
        post({ id: "c1", message: userMessage(), model: "openai/gpt-5" }),
        context,
      );

      expect([call, created.status >= 400]).toEqual([call, true]);
    }
  });

  it("stops the running answer", async () => {
    const { assistant, context, fake } = setup();

    expect((await assistant.stop("c1", context)).status).toBe(204);
    expect((await assistant.stop("missing", context)).status).toBe(403);
    expect(fake.stops).toEqual(["c1", "missing"]);
  });

  it("names the run a prepared turn took the chat over from", async () => {
    const displaced = {
      runId: "run0",
      streamId: "s0",
      engine: "workflow",
      externalRunId: "wold",
    };

    const { assistant, context } = setup({}, fakeChats({ displaced }));

    const turn = await assistant.prepare(
      { id: "c1", message: userMessage() },
      context,
    );

    expect(turn).toMatchObject({ displaced });

    const plain = setup();

    const without = await plain.assistant.prepare(
      { id: "c1", message: userMessage() },
      plain.context,
    );

    expect(without).not.toHaveProperty("displaced");
  });

  it("prepares a claimed turn without answering it", async () => {
    const { assistant, context, fake, run } = setup();

    const turn = await assistant.prepare(
      { id: "c1", message: userMessage() },
      context,
      { engine: "workflow" },
    );

    if (turn instanceof Response) {
      throw new TypeError("expected a turn");
    }

    expect(turn.chat.id).toBe("c1");
    expect(turn.model).toBe("openai/gpt-5");
    expect(turn.parentId).toBe("u1");
    expect(turn.messages).toEqual([
      { role: "user", content: [{ type: "text", text: "Hi" }] },
    ]);
    // The caller holds the claim: it answers under it or releases it.
    expect(turn).toMatchObject({
      streamId: "id1",
      messageId: "id2",
      runId: "run1",
    });
    expect(fake.claims).toEqual([
      {
        chatId: "c1",
        streamId: "id1",
        model: "openai/gpt-5",
        messageId: "id2",
        engine: "workflow",
      },
    ]);
    expect(fake.order).toEqual(["claim", "appendUser"]);
    expect(run).not.toHaveBeenCalled();
    expect(fake.released).toEqual([]);

    const bad = await assistant.prepare({ id: 1 }, context);

    expect(bad instanceof Response && bad.status).toBe(400);
  });

  it("sends the stream options and the metadata helper", async () => {
    const { assistant, context, pending } = setup({
      stream: (args) => ({ ...assistantMetadata(args), sendStart: true }),
    });

    const body = await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();

    await Promise.all(pending);

    expect(body).toContain('"messageMetadata":{"model":"openai/gpt-5"');
    expect(body).toContain('"finishReason":"stop"');
    expect(body).toContain('"totalTokens":10');
  });

  it("takes stream options as an object", async () => {
    const { assistant, context, pending } = setup({
      stream: { sendFinish: false },
    });

    const body = await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();

    await Promise.all(pending);

    expect(body).not.toContain('"type":"finish"');
  });

  it("checks the message against the validation schemas", async () => {
    const { assistant, context, run } = setup({
      validate: {
        metadataSchema: jsonSchema(
          { type: "object" },
          {
            validate: (value) =>
              isRecord(value) && value["source"] === "web"
                ? { success: true, value }
                : { success: false, error: new Error("Expected web") },
          },
        ),
      },
    });

    const bad = await assistant.respond(
      post({
        id: "c1",
        message: { ...userMessage(), metadata: { source: 1 } },
      }),
      context,
    );

    expect(bad.status).toBe(422);
    expect(await bad.json()).toMatchObject({ code: "AI_MESSAGE_INVALID" });
    expect(run).not.toHaveBeenCalled();

    const good = await assistant.respond(
      post({
        id: "c1",
        message: { ...userMessage(), metadata: { source: "web" } },
      }),
      context,
    );

    expect(good.status).toBe(200);
  });

  it("answers with the mapped error when the provider refuses the start", async () => {
    const { assistant, context } = setup({
      run: () => {
        throw new APICallError({
          message: "slow down",
          url: "https://p.test",
          requestBodyValues: {},
          statusCode: 429,
        });
      },
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(429);
    expect(await response.json()).toMatchObject({
      code: "AI_PROVIDER_RATE_LIMITED",
    });
  });

  it("sends a fixed message for a stream error by default", async () => {
    const failing = new MockLanguageModelV4({
      doStream: async () => ({
        stream: convertArrayToReadableStream([
          { type: "stream-start", warnings: [] },
          {
            type: "error",
            error: new APICallError({
              message: "key sk-123 is invalid",
              url: "https://p.test",
              requestBodyValues: {},
              statusCode: 401,
            }),
          },
        ]),
      }),
    });

    const onFinish = vi.fn();

    const { assistant, context, fake, pending } = setup({
      onFinish,
      run: (args) => streamText({ model: failing, messages: args.messages }),
    });

    const body = await (
      await assistant.respond(
        post({ id: "c1", message: userMessage() }),
        context,
      )
    ).text();

    await Promise.all(pending);

    expect(body).toContain("The model provider refused the credentials.");
    expect(body).not.toContain("sk-123");
    expect(fake.saved).toEqual([
      expect.objectContaining({
        opts: expect.objectContaining({ status: "error" }),
      }),
    ]);
    expect(fake.released).toEqual([
      expect.objectContaining({
        opts: expect.objectContaining({
          status: "failed",
          error: expect.stringContaining("key sk-123 is invalid"),
        }),
      }),
    ]);
    expect(onFinish).toHaveBeenCalledWith(
      expect.objectContaining({ status: "failed" }),
    );
  });

  describe("tool approvals", () => {
    const requested = (signature = "sig-1"): UIMessage => ({
      id: "a1",
      role: "assistant",
      parts: [
        {
          type: "tool-deleteRow",
          toolCallId: "call1",
          state: "approval-requested",
          input: { id: 7 },
          approval: { id: "ap1", signature },
        },
      ],
    });

    const seeded = (over: Partial<AssistantOptions> = {}) => {
      const made = setup(over);
      made.fake.raw.set("c1", record("c1"));
      made.fake.seed(fromUIMessage(userMessage()), undefined);
      made.fake.seed(fromUIMessage(requested()), "u1", {
        format: AI_SDK_UI_FORMAT,
        native: requested(),
      });

      return made;
    };

    const decision = (approved: boolean, signature = "sig-1"): UIMessage => ({
      id: "a1",
      role: "assistant",
      parts: [
        {
          type: "tool-deleteRow",
          toolCallId: "call1",
          state: "approval-responded",
          // The client cannot change what the tool ran with.
          input: { id: 999 },
          approval: { id: "ap1", approved, signature, reason: "ok" },
        },
      ],
    });

    it("copies only the decision onto the stored message and continues it", async () => {
      const seen: UIMessage[][] = [];

      const { assistant, context, fake, pending } = seeded({
        run: (args) => {
          seen.push([...args.uiMessages]);

          return streamText({ model: mockModel(), messages: args.messages });
        },
      });

      const response = await assistant.respond(
        post({ id: "c1", message: decision(true) }),
        context,
      );

      expect(response.status).toBe(200);

      await response.text();
      await Promise.all(pending);

      expect(seen[0]?.at(-1)?.parts[0]).toMatchObject({
        state: "approval-responded",
        input: { id: 7 },
        approval: {
          id: "ap1",
          approved: true,
          signature: "sig-1",
          reason: "ok",
        },
      });

      expect(fake.saved).toHaveLength(1);
      expect(fake.saved[0]).toMatchObject({
        message: { id: "a1" },
        opts: { parentId: "u1" },
      });
    });

    it("keeps a denial", async () => {
      const seen: UIMessage[][] = [];

      const { assistant, context, pending } = seeded({
        run: (args) => {
          seen.push([...args.uiMessages]);

          return streamText({ model: mockModel(), messages: args.messages });
        },
      });

      await (
        await assistant.respond(
          post({ id: "c1", message: decision(false) }),
          context,
        )
      ).text();

      await Promise.all(pending);

      expect(seen[0]?.at(-1)?.parts[0]).toMatchObject({
        approval: { approved: false },
      });
    });

    it("refuses a signature that differs from the stored one", async () => {
      const run = vi.fn();
      const { assistant, context } = seeded({ run, toolApprovalSecret: "s" });

      const response = await assistant.respond(
        post({ id: "c1", message: decision(true, "forged") }),
        context,
      );

      expect(response.status).toBe(403);
      expect(run).not.toHaveBeenCalled();
    });

    it("refuses a decision that matches no pending request", async () => {
      const run = vi.fn();
      const { assistant, context } = seeded({ run });

      const stale = decision(true);
      const [part] = stale.parts;

      if (
        part?.type !== "tool-deleteRow" ||
        part.state !== "approval-responded"
      ) {
        throw new Error("fixture");
      }

      const response = await assistant.respond(
        post({
          id: "c1",
          message: {
            ...stale,
            parts: [{ ...part, approval: { ...part.approval, id: "other" } }],
          },
        }),
        context,
      );

      expect(response.status).toBe(409);
      expect(run).not.toHaveBeenCalled();
    });
  });
});

describe("createAssistant prompt cache", () => {
  it("adds the gateway session of the chat and hands the run the tool order", async () => {
    const { assistant, context, pending, run } = setup({
      promptCache: { toolOrder: ["search", "read"] },
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    await response.text();
    await Promise.all(pending);

    expect(run.mock.calls[0]?.[0]).toMatchObject({
      providerOptions: { gateway: { caching: "auto", sessionId: "chat:c1" } },
      toolOrder: ["search", "read"],
    });
  });

  it("leaves the gateway options as they were without promptCache", async () => {
    const { assistant, context } = setup();

    const turn = await assistant.prepare(
      { id: "c1", message: userMessage() },
      context,
    );

    if (turn instanceof Response) {
      throw new TypeError("expected a turn");
    }

    expect(turn.providerOptions.gateway).not.toHaveProperty("caching");
    expect(turn.providerOptions.gateway).not.toHaveProperty("sessionId");
    expect(turn).not.toHaveProperty("toolOrder");
  });
});

describe("createAssistant summary", () => {
  const summary = {
    afterMessages: 4,
    keep: 2,
    summarize: vi.fn(
      async (input: { messages: UIMessage[]; previous: string | undefined }) =>
        `${input.previous ?? "start"}+${input.messages.length}`,
    ),
  };

  /** A chat with `exchanges` stored question and answer pairs. */
  function seeded(exchanges: number, options = {}) {
    const fake = fakeChats(options);
    let parentId: string | undefined;

    for (let index = 0; index < exchanges; index += 1) {
      fake.seed(
        fromUIMessage(userMessage(`q${index}`, `Question ${index}`)),
        parentId,
      );
      fake.seed(
        {
          id: `a${index}`,
          role: "assistant",
          parts: [{ type: "text", text: `Answer ${index}` }],
        },
        `q${index}`,
      );
      parentId = `a${index}`;
    }

    fake.raw.set("c1", record("c1", { leafId: parentId }));

    return fake;
  }

  async function prepared(
    s: ReturnType<typeof setup>,
    id: string,
  ): Promise<{ messages: unknown[]; uiMessages: UIMessage[] }> {
    const turn = await s.assistant.prepare(
      { id: "c1", message: userMessage(id, `Question ${id}`) },
      s.context,
    );

    if (turn instanceof Response) {
      throw new TypeError(`expected a turn, got ${turn.status}`);
    }

    await s.fake.chats.runs.release({
      chatId: "c1",
      streamId: turn.streamId,
      status: "cancelled",
    });

    return turn;
  }

  it("summarizes the older messages once and stores the summary on the chat", async () => {
    const s = setup({ summary }, seeded(2));
    const turn = await prepared(s, "q2");

    // Five stored messages pass the threshold of four.
    expect(s.fake.summaries).toEqual([
      { chatId: "c1", summary: "start+2", throughMessageId: "a0" },
    ]);
    expect(turn.uiMessages.map((message) => message.id)).toEqual([
      "q1",
      "a1",
      "q2",
    ]);
    expect(JSON.stringify(turn.messages[0])).toContain(
      "<conversation-summary>\\nstart+2\\n</conversation-summary>",
    );
  });

  it("keeps the start of the prompt the same on the turns that follow", async () => {
    const s = setup({ summary }, seeded(2));
    const first = await prepared(s, "q2");
    const second = await prepared(s, "q3");

    // The stored summary is sent again as it is; nothing is summarized anew.
    expect(s.fake.summaries).toHaveLength(1);
    expect(
      JSON.stringify(second.messages.slice(0, first.messages.length)),
    ).toBe(JSON.stringify(first.messages));
  });

  it("answers from the whole history when the summary can't be stored", async () => {
    const onStoreError = vi.fn();

    const s = setup(
      { summary, onStoreError },
      seeded(2, {
        failAt: { call: "setSummary", error: dbError("network", "offline") },
      }),
    );

    const turn = await prepared(s, "q2");

    expect(turn.uiMessages).toHaveLength(5);
    expect(onStoreError).toHaveBeenCalledWith(
      expect.objectContaining({ kind: "network" }),
      "summary",
    );
  });
});
