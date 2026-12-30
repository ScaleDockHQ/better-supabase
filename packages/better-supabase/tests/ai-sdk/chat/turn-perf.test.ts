import type { ToolSet, UIMessage } from "ai";

import { jsonSchema } from "ai";
import { describe, expect, it, vi } from "vitest";

import type { AiChat } from "../../../src/blocks/ai-chat/index.ts";

import { StatsRecorder } from "../../../src/core/stats.ts";
import {
  DB_CALLS_HEADER,
  formatDbStats,
} from "../../../src/server/entries/timing.ts";
import { expectDbBudget } from "../../../src/testing/budget.ts";
import { expectStablePromptPrefix } from "../../../src/testing/prompt-cache.ts";
import { fakeChats, post, record, setup, userMessage } from "./fakes.ts";

/**
 * Wraps every async method on `chats` so each DB call is tracked by
 * `StatsRecorder` (measuring both total calls and sequential round-trip
 * waves).
 */
function recordedChats(chats: AiChat, stats: StatsRecorder): AiChat {
  const tick = (): Promise<void> =>
    new Promise((resolve) => {
      setTimeout(resolve, 10);
    });

  const wrap = <T extends (...args: never[]) => unknown>(
    name: string,
    fn: T,
  ): T =>
    ((...args: Parameters<T>) => {
      const end = stats.begin(name);

      return Promise.resolve(tick())
        .then(() => fn(...args))
        .finally(() => {
          end();
        });
    }) as unknown as T;

  return {
    ...chats,
    chats: {
      ...chats.chats,
      get: wrap("ai_chats.get()", (...args) => chats.chats.get(...args)),
      create: wrap("ai_chats.create()", (...args) =>
        chats.chats.create(...args),
      ),
      setSummary: wrap("ai_chats.setSummary()", (...args) =>
        chats.chats.setSummary(...args),
      ),
    },
    models: {
      ...chats.models,
      allowed: wrap("ai_models.allowed()", (...args) =>
        chats.models.allowed(...args),
      ),
    },
    messages: {
      ...chats.messages,
      appendUser: wrap("ai_messages.appendUser()", (...args) =>
        chats.messages.appendUser(...args),
      ),
      path: wrap("ai_messages.path()", (...args) =>
        chats.messages.path(...args),
      ),
      saveAssistant: wrap("ai_messages.saveAssistant()", (...args) =>
        chats.messages.saveAssistant(...args),
      ),
    },
    runs: {
      ...chats.runs,
      claim: wrap("ai_runs.claim()", (...args) => chats.runs.claim(...args)),
      release: wrap("ai_runs.release()", (...args) =>
        chats.runs.release(...args),
      ),
    },
  };
}

describe("createAssistant DB budget and turn parallelization", () => {
  it("overlaps chats.get with models.allowed and stays within DB wave budget", async () => {
    const fake = fakeChats({ models: ["openai/gpt-5"] });
    fake.raw.set("c1", record("c1"));

    const stats = new StatsRecorder();
    const { assistant, context, pending } = setup({}, fake);

    const trackedContext = {
      ...context,
      chats: recordedChats(fake.chats, stats),
    };

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage("u1", "Hello") }),
      trackedContext,
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    const snapshot = stats.snapshot();

    const metered = new Response(null, {
      headers: { [DB_CALLS_HEADER]: formatDbStats(snapshot) },
    });

    // 7 calls (get, allowed, claim, appendUser, path, saveAssistant, release)
    // fit in 6 waves because chats.get and models.allowed overlap in wave 1
    // (previously 7 sequential waves).
    const measured = expectDbBudget(metered, { maxCalls: 7, maxWaves: 6 });

    expect(measured.calls).toBe(7);
    expect(measured.waves).toBe(6);

    const getTrace = snapshot.trace?.find(
      (entry) => entry.name === "ai_chats.get()",
    );

    const allowedTrace = snapshot.trace?.find(
      (entry) => entry.name === "ai_models.allowed()",
    );

    expect(getTrace?.wave).toBe(1);
    expect(allowedTrace?.wave).toBe(1);
  });

  it("overlaps summarizedHistory with async options.tools resolution", async () => {
    const fake = fakeChats({ models: ["openai/gpt-5"] });
    fake.raw.set("c1", record("c1", { leafId: "a1" }));
    fake.seed(
      { id: "u0", role: "user", parts: [{ type: "text", text: "Old 1" }] },
      undefined,
    );
    fake.seed(
      { id: "a0", role: "assistant", parts: [{ type: "text", text: "Ans 1" }] },
      "u0",
    );
    fake.seed(
      { id: "u1", role: "user", parts: [{ type: "text", text: "Old 2" }] },
      "a0",
    );
    fake.seed(
      { id: "a1", role: "assistant", parts: [{ type: "text", text: "Ans 2" }] },
      "u1",
    );

    const stats = new StatsRecorder();
    let activeCount = 0;
    let maxConcurrent = 0;

    const { assistant, context, pending } = setup(
      {
        summary: {
          keep: 2,
          afterMessages: 4,
          summarize: async () => {
            activeCount += 1;
            maxConcurrent = Math.max(maxConcurrent, activeCount);
            await new Promise<void>((resolve) => {
              setTimeout(resolve, 20);
            });
            activeCount -= 1;

            return "Summary of earlier turns.";
          },
        },
        tools: async () => {
          activeCount += 1;
          maxConcurrent = Math.max(maxConcurrent, activeCount);
          const end = stats.begin("app_tools.load()");
          await new Promise<void>((resolve) => {
            setTimeout(resolve, 20);
          });
          end();
          activeCount -= 1;

          return {
            lookup: {
              description: "lookup",
              inputSchema: jsonSchema({ type: "object" }),
            },
          };
        },
      },
      fake,
    );

    const trackedContext = {
      ...context,
      chats: recordedChats(fake.chats, stats),
    };

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage("u2", "New question") }),
      trackedContext,
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    expect(maxConcurrent).toBe(2);
    expect(fake.summaries).toHaveLength(1);
  });

  it("wires promptCache.markers onto args.tools and exposes args.promptCache", async () => {
    const fake = fakeChats({ models: ["openai/gpt-5"] });
    fake.raw.set("c1", record("c1"));

    const lookup: ToolSet[string] = {
      description: "lookup",
      inputSchema: jsonSchema({ type: "object" }),
    };

    const extra: ToolSet[string] = {
      description: "extra",
      inputSchema: jsonSchema({ type: "object" }),
    };

    const { assistant, context, pending, run } = setup(
      {
        tools: { lookup, extra },
        promptCache: {
          toolOrder: ["lookup"],
          markers: { tools: true, system: true, ttl: "5m" },
        },
      },
      fake,
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage("u1", "Hi") }),
      context,
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    const runArgs = run.mock.calls[0]?.[0];

    expect(runArgs?.toolOrder).toEqual(["lookup"]);
    expect(runArgs?.promptCache).toMatchObject({
      caching: "auto",
      sessionId: "chat:c1",
      tools: "5m",
      system: "5m",
    });
    expect(runArgs?.tools?.["lookup"]?.providerOptions).toEqual({
      anthropic: { cacheControl: { type: "ephemeral", ttl: "5m" } },
    });
    expect(runArgs?.tools?.["extra"]?.providerOptions).toBeUndefined();
  });

  it("respects promptCache.markers: false by leaving args.tools unmarked", async () => {
    const fake = fakeChats({ models: ["openai/gpt-5"] });
    fake.raw.set("c1", record("c1"));

    const lookup: ToolSet[string] = {
      description: "lookup",
      inputSchema: jsonSchema({ type: "object" }),
    };

    const { assistant, context, pending, run } = setup(
      {
        tools: { lookup },
        promptCache: { toolOrder: ["lookup"], markers: false },
      },
      fake,
    );

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage("u1", "Hi") }),
      context,
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    const runArgs = run.mock.calls[0]?.[0];

    expect(runArgs?.tools?.["lookup"]?.providerOptions).toBeUndefined();
    expect(runArgs?.promptCache?.tools).toBeUndefined();
    expect(runArgs?.promptCache?.system).toBeUndefined();
  });
});

describe("createAssistant prompt prefix byte stability", () => {
  it("keeps an identical prompt prefix across interrupted tool calls and reordered jsonb keys", async () => {
    const fake = fakeChats({ models: ["openai/gpt-5"] });
    fake.raw.set("c1", record("c1"));

    const lookup: ToolSet[string] = {
      description: "lookup",
      inputSchema: jsonSchema({ type: "object" }),
    };

    const run = vi.fn();

    const firstAssistant: UIMessage = {
      id: "a1",
      role: "assistant",
      parts: [
        {
          type: "tool-lookup",
          toolCallId: "call1",
          state: "output-available",
          input: { z: 2, a: { second: true, first: 1 } },
          output: { status: "ok", record: { name: "Ada", id: "1" } },
        },
        {
          type: "tool-lookup",
          toolCallId: "call2",
          state: "input-available",
          input: { b: 2, a: 1 },
        },
      ],
    };

    fake.seed(
      { id: "u1", role: "user", parts: [{ type: "text", text: "First" }] },
      undefined,
    );
    fake.seed({ id: "a1", role: "assistant", parts: [] }, "u1", {
      format: "ai-sdk-ui",
      native: firstAssistant,
    });

    const { assistant, context } = setup({ tools: { lookup } }, fake);

    const turn1 = await assistant.prepare(
      { id: "c1", message: userMessage("u2", "Continue") },
      context,
    );

    expect(turn1).not.toBeInstanceOf(Response);

    if (turn1 instanceof Response) {
      return;
    }

    // Release claim and simulate Postgres jsonb reordering the stored native
    // message keys before turn 2 arrives.
    await context.chats.runs.release({
      chatId: "c1",
      streamId: turn1.streamId,
      status: "completed",
    });

    const reorderedAssistant: UIMessage = {
      id: "a1",
      role: "assistant",
      parts: [
        {
          type: "tool-lookup",
          toolCallId: "call1",
          state: "output-available",
          input: { a: { first: 1, second: true }, z: 2 },
          output: { record: { id: "1", name: "Ada" }, status: "ok" },
        },
        {
          type: "tool-lookup",
          toolCallId: "call2",
          state: "input-available",
          input: { a: 1, b: 2 },
        },
      ],
    };

    fake.seed({ id: "a1", role: "assistant", parts: [] }, "u1", {
      format: "ai-sdk-ui",
      native: reorderedAssistant,
    });

    const turn2 = await assistant.prepare(
      { id: "c1", message: userMessage("u3", "Follow up") },
      context,
    );

    expect(turn2).not.toBeInstanceOf(Response);

    if (turn2 instanceof Response) {
      return;
    }

    // Interrupted tool call `call2` was settled into a deterministic error
    // output instead of being dropped, and both turns share byte-for-byte
    // identical prefix messages despite jsonb key reordering.
    expectStablePromptPrefix(turn1.messages, turn2.messages);

    expect(run).not.toHaveBeenCalled();
  });
});
