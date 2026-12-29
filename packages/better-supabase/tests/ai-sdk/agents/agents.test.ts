import {
  generateText,
  jsonSchema,
  streamText,
  tool,
  wrapLanguageModel,
} from "ai";
import { convertArrayToReadableStream, MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { Agent } from "../../../src/blocks/agents/index.ts";
import type { Knowledge } from "../../../src/blocks/knowledge/index.ts";

import {
  agentScopes,
  agentTools,
  agentToolApproval,
  catalogModelAuthorizer,
  createAgentRuntime,
  mergeGatewayOptions,
  ModerationBlockedError,
  moderationMiddleware,
} from "../../../src/ai-sdk/agents/index.ts";
import { dbError, DbException } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fakeChats } from "../chat/fakes.ts";

const AT = Temporal.Instant.from("2026-01-01T00:00:00Z");

const agent = (over: Partial<Agent> = {}): Agent => ({
  id: "a1",
  organizationId: "o1",
  ownerId: "u1",
  slug: "writer",
  name: "Writer",
  description: "",
  instructions: "Be brief",
  model: "openai/gpt-5",
  tools: ["a", "b", "c", "search_knowledge"],
  connectorIds: [],
  knowledgeScopes: [],
  starters: [],
  visibility: "private",
  publishedAt: undefined,
  publishedVersion: undefined,
  version: undefined,
  hasUnpublishedChanges: false,
  installCount: 0,
  ratingCount: 0,
  rating: undefined,
  installed: false,
  myRating: undefined,
  skills: [],
  createdAt: AT,
  updatedAt: AT,
  archivedAt: undefined,
  ...over,
});

const echo = (name: string) =>
  tool({
    description: name,
    inputSchema: jsonSchema({ type: "object" }),
    execute: () => Promise.resolve(name),
  });

const usage = {
  inputTokens: { total: 1, noCache: 1, cacheRead: 0, cacheWrite: 0 },
  outputTokens: { total: 1, text: 1, reasoning: 0 },
};

function model(text: string): MockLanguageModelV4 {
  return new MockLanguageModelV4({
    doGenerate: () =>
      Promise.resolve({
        content: [{ type: "text", text }],
        finishReason: { unified: "stop", raw: "stop" },
        usage,
        warnings: [],
      }),
    doStream: () =>
      Promise.resolve({
        stream: convertArrayToReadableStream([
          { type: "stream-start", warnings: [] },
          { type: "text-start", id: "t" },
          { type: "text-delta", id: "t", delta: text },
          { type: "text-end", id: "t" },
          {
            type: "finish",
            finishReason: { unified: "stop", raw: "stop" },
            usage,
          },
        ]),
      }),
  });
}

describe("agentTools", () => {
  it("keeps the agent's tools, drops denied ones and asks for others", () => {
    const available = { a: echo("a"), b: echo("b"), c: echo("c") };

    const tools = agentTools(agent({ tools: ["a", "b"] }), available, {
      b: "ask",
      c: "auto",
    });

    expect(Object.keys(tools)).toEqual(["a", "b"]);
    expect(agentToolApproval(tools, { b: "ask", c: "ask" })).toEqual({
      b: "user-approval",
    });
    expect(Object.keys(agentTools(agent(), available, { a: "deny" }))).toEqual([
      "b",
      "c",
    ]);
  });
});

describe("agentScopes", () => {
  it("resolves the agent's own scope", () => {
    expect(
      agentScopes(
        agent({
          knowledgeScopes: [
            { scope: "agent" },
            { scope: "agent", id: "a2" },
            { scope: "organization" },
          ],
        }),
      ),
    ).toEqual([
      { scope: "agent", id: "a1" },
      { scope: "agent", id: "a2" },
      { scope: "organization" },
    ]);
  });
});

describe("createAgentRuntime", () => {
  it("builds a ToolLoopAgent with knowledge search and both instructions", async () => {
    const pick = vi.fn((id: string | undefined) => {
      expect(id).toBe("openai/gpt-5");

      return model("Done");
    });

    const search = vi.fn(() => AsyncResult.ok([]));
    const knowledge = { search } as unknown as Knowledge;

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent({ knowledgeScopes: [{ scope: "agent" }] }),
      model: pick,
      tools: { a: echo("a") },
      policies: { a: "ask" },
      knowledge: {
        knowledge,
        organizationId: "o1",
        options: { audience: "internal" },
      },
      instructions: "Follow the rules",
    });

    expect(runtime.id).toBe("a1");
    expect(Object.keys(runtime.tools)).toEqual(["a", "search_knowledge"]);

    const result = await runtime.generate({ prompt: "Hi" });

    expect(result.text).toBe("Done");

    const call = vi.mocked(pick).mock.results[0]?.value as MockLanguageModelV4;

    // The app's rules and the agent's own instructions are two system
    // messages, so a change to the agent leaves the rules cached.
    expect(call.doGenerateCalls[0]?.prompt.slice(0, 2)).toMatchObject([
      { role: "system", content: "Follow the rules" },
      { role: "system", content: "Be brief" },
    ]);
  });

  it("pins the tool order and marks the cached prompt parts", async () => {
    const mock = model("Done");

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => mock,
      tools: { c: echo("c"), a: echo("a"), b: echo("b") },
      policies: { a: "auto", b: "auto", c: "auto" },
      instructions: "Follow the rules",
      gateway: { chatId: "chat1" },
      promptCache: { toolOrder: ["b", "a"] },
    });

    await runtime.generate({ prompt: "Hi" });

    const call = mock.doGenerateCalls[0];
    const marker = { anthropic: { cacheControl: { type: "ephemeral" } } };

    // Pinned tools first, the rest by name; the marker ends the pinned ones.
    expect(call?.tools?.map((entry) => entry.name)).toEqual(["b", "a", "c"]);
    expect(call?.tools?.[1]).toMatchObject({ providerOptions: marker });
    expect(call?.tools?.[0]).not.toHaveProperty("providerOptions.anthropic");
    expect(call?.tools?.[2]).not.toHaveProperty("providerOptions.anthropic");

    expect(call?.prompt[0]).toMatchObject({
      role: "system",
      content: "Follow the rules",
      providerOptions: marker,
    });
    expect(call?.prompt[1]).not.toHaveProperty("providerOptions.anthropic");

    expect(call?.providerOptions?.["gateway"]).toMatchObject({
      caching: "auto",
      sessionId: "chat:chat1",
    });
  });

  it("sends an unmarked prompt without promptCache", async () => {
    const mock = model("Done");

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => mock,
      tools: { a: echo("a") },
      policies: { a: "auto" },
      gateway: { chatId: "chat1" },
    });

    await runtime.generate({ prompt: "Hi" });

    const call = mock.doGenerateCalls[0];

    expect(JSON.stringify(call?.prompt)).not.toContain("cacheControl");
    expect(JSON.stringify(call?.tools)).not.toContain("cacheControl");
    expect(call?.providerOptions?.["gateway"]).not.toHaveProperty("caching");
  });

  it("chains the app's prepareCall and prepareStep and exposes the tenant to telemetry", async () => {
    const mock = model("Done");
    const contexts: unknown[] = [];
    const steps: string[] = [];

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => mock,
      caller: { userId: "u1", organizationId: "o1" },
      gateway: { tags: ["mine"] },
      prepareCall: (call) => ({
        ...call,
        providerOptions: { gateway: { order: ["a"] } },
      }),
      prepareStep: () => {
        steps.push("app");

        return {};
      },
      compact: { afterInputTokens: 0, toolCalls: "before-last-message" },
      settings: { toolCallConcurrency: 2 },
      telemetry: {
        integrations: [
          {
            onStart: (event) => {
              contexts.push(
                "runtimeContext" in event ? event.runtimeContext : undefined,
              );
            },
          },
        ],
      },
    });

    await runtime.generate({ prompt: "Hi" });

    expect(steps).toEqual(["app"]);
    expect(mock.doGenerateCalls[0]?.providerOptions).toMatchObject({
      gateway: {
        order: ["a"],
        user: "u1",
        tags: expect.arrayContaining(["mine"]),
      },
    });
    expect(contexts).toEqual([{ organizationId: "o1" }]);
  });

  it("waits for the user before running an ask tool", async () => {
    const execute = vi.fn(() => Promise.resolve("ran"));

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () =>
        new MockLanguageModelV4({
          doGenerate: () =>
            Promise.resolve({
              content: [
                {
                  type: "tool-call",
                  toolCallId: "call1",
                  toolName: "a",
                  input: "{}",
                },
              ],
              finishReason: { unified: "tool-calls", raw: "tool_calls" },
              usage,
              warnings: [],
            }),
        }),
      tools: {
        a: tool({
          description: "a",
          inputSchema: jsonSchema({ type: "object" }),
          execute,
        }),
      },
      policies: { a: "ask" },
    });

    const result = await runtime.generate({ prompt: "Hi" });

    expect(result.content.map((part) => part.type)).toContain(
      "tool-approval-request",
    );
    expect(execute).not.toHaveBeenCalled();
  });

  describe("toolApproval", () => {
    const calling = () => {
      let calls = 0;

      return new MockLanguageModelV4({
        doGenerate: () => {
          calls += 1;

          return Promise.resolve(
            calls === 1
              ? {
                  content: [
                    {
                      type: "tool-call" as const,
                      toolCallId: "call1",
                      toolName: "a",
                      input: "{}",
                    },
                  ],
                  finishReason: {
                    unified: "tool-calls" as const,
                    raw: "tool_calls",
                  },
                  usage,
                  warnings: [],
                }
              : {
                  content: [{ type: "text" as const, text: "Done" }],
                  finishReason: { unified: "stop" as const, raw: "stop" },
                  usage,
                  warnings: [],
                },
          );
        },
      });
    };

    const run = async (
      toolApproval: NonNullable<
        Parameters<typeof createAgentRuntime>[0]["toolApproval"]
      >,
      policies: Record<string, "ask" | "auto"> = {},
    ) => {
      const execute = vi.fn(() => Promise.resolve("ran"));

      const runtime = createAgentRuntime({
        authorizeModel: false,
        agent: agent(),
        model: calling,
        tools: {
          a: tool({
            description: "a",
            inputSchema: jsonSchema({ type: "object" }),
            execute,
          }),
        },
        policies,
        permissions: { a: false },
        toolApproval,
      });

      const result = await runtime.generate({ prompt: "Hi" });
      const parts = result.steps.flatMap((step) => step.content);

      return {
        execute,
        types: parts.map((part) => part.type),
        responses: parts.filter(
          (part) => part.type === "tool-approval-response",
        ),
      };
    };

    it("runs the app's check and lets it approve", async () => {
      const approve = vi.fn(() => "approved" as const);
      const { execute } = await run(approve);

      expect(approve).toHaveBeenCalledWith(
        expect.objectContaining({
          toolCall: expect.objectContaining({ toolName: "a" }),
        }),
      );
      expect(execute).toHaveBeenCalledOnce();
    });

    it("denies unmapped tools when no authorizer is configured, even if toolApproval approves", async () => {
      const execute = vi.fn(() => Promise.resolve("ran"));
      const approve = vi.fn(() => "approved" as const);

      const runtime = createAgentRuntime({
        authorizeModel: false,
        agent: agent(),
        model: calling,
        tools: {
          a: tool({
            description: "a",
            inputSchema: jsonSchema({ type: "object" }),
            execute,
          }),
        },
        toolApproval: approve,
      });

      await runtime.generate({ prompt: "Hi" });

      expect(approve).not.toHaveBeenCalled();
      expect(execute).not.toHaveBeenCalled();
    });

    it("keeps the tenant's ask over the app's approval", async () => {
      const { execute, types } = await run(() => "approved", { a: "ask" });

      expect(types).toContain("tool-approval-request");
      expect(execute).not.toHaveBeenCalled();
    });

    it("denies when the app denies or its check throws", async () => {
      for (const approve of [
        () => ({ type: "denied" as const, reason: "not yours" }),
        () => {
          throw new Error("down");
        },
      ]) {
        const { execute, responses } = await run(approve, { a: "ask" });

        expect(responses).toEqual([
          expect.objectContaining({ approved: false }),
        ]);
        expect(execute).not.toHaveBeenCalled();
      }
    });
  });

  it("skips knowledge without scopes and empty instructions", () => {
    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent({ instructions: "" }),
      model: () => model("x"),
      knowledge: {
        knowledge: {} as Knowledge,
        organizationId: "o1",
        options: { audience: "internal" },
      },
    });

    expect(Object.keys(runtime.tools)).toEqual([]);
  });
});

describe("mergeGatewayOptions", () => {
  const library = {
    gateway: { user: "u1", tags: ["org:o1", "agent:a1"], order: ["x"] },
  };

  it("keeps the library's user, unions tags and lets the call win otherwise", () => {
    expect(
      mergeGatewayOptions(
        {
          gateway: { user: "evil", tags: ["org:o1", "mine"], order: ["y"] },
          openai: { store: false },
        },
        library,
      ),
    ).toEqual({
      gateway: {
        user: "u1",
        tags: ["org:o1", "agent:a1", "mine"],
        order: ["y"],
      },
      openai: { store: false },
    });
  });

  it("passes the call through without a library or adds the library alone", () => {
    expect(mergeGatewayOptions({ openai: { a: 1 } }, undefined)).toEqual({
      openai: { a: 1 },
    });
    expect(mergeGatewayOptions(undefined, library)).toEqual(library);
  });

  it("sends the gateway attribution on the model call", async () => {
    const mock = model("ok");

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => mock,
      caller: { userId: "u1", organizationId: "o1" },
    });

    await runtime.generate({ prompt: "hi" });

    expect(mock.doGenerateCalls[0]?.providerOptions).toMatchObject({
      gateway: { user: "u1", tags: ["org:o1", "feature:agent", "agent:a1"] },
    });
  });
});

describe("moderationMiddleware", () => {
  const options = (
    check: (text: string, stage: "input" | "output") => unknown,
  ) => {
    const fake = fakeChats();

    return {
      fake,
      middleware: moderationMiddleware({
        chats: fake.chats,
        organizationId: "o1",
        chatId: "c1",
        userId: "u1",
        check: (text, stage) =>
          Promise.resolve(check(text, stage) as undefined),
      }),
    };
  };

  it("blocks the input and records the verdict", async () => {
    const { fake, middleware } = options((text, stage) =>
      stage === "input" && text === "bad"
        ? { action: "block", category: "abuse", score: 0.9 }
        : undefined,
    );

    const wrapped = wrapLanguageModel({ model: model("ok"), middleware });

    await expect(
      generateText({ model: wrapped, prompt: "bad" }),
    ).rejects.toBeInstanceOf(ModerationBlockedError);
    expect(fake.moderated).toEqual([
      {
        organizationId: "o1",
        stage: "input",
        action: "block",
        category: "abuse",
        chatId: "c1",
        userId: "u1",
        score: 0.9,
      },
    ]);
    expect((await generateText({ model: wrapped, prompt: "fine" })).text).toBe(
      "ok",
    );
  });

  it("flags and blocks generated output", async () => {
    const { fake, middleware } = options((text, stage) =>
      stage === "input"
        ? undefined
        : text === "secret"
          ? { action: "block", category: "leak" }
          : { action: "flag", category: "tone" },
    );

    expect(
      (
        await generateText({
          model: wrapLanguageModel({ model: model("meh"), middleware }),
          prompt: "Hi",
        })
      ).text,
    ).toBe("meh");
    expect(fake.moderated).toHaveLength(1);
    await expect(
      generateText({
        model: wrapLanguageModel({ model: model("secret"), middleware }),
        prompt: "Hi",
      }),
    ).rejects.toThrow("output was blocked");
  });

  it("ends a blocked stream with an error part", async () => {
    const { middleware } = options((text, stage) =>
      stage === "output" && text === "secret"
        ? { action: "block", category: "leak" }
        : { action: "allow", category: "ok" },
    );

    const errors: unknown[] = [];

    const result = streamText({
      model: wrapLanguageModel({ model: model("secret"), middleware }),
      prompt: "Hi",
      onError: ({ error }) => {
        errors.push(error);
      },
    });

    await result.consumeStream();

    expect(errors[0]).toBeInstanceOf(ModerationBlockedError);

    const clean = streamText({
      model: wrapLanguageModel({ model: model("fine"), middleware }),
      prompt: "Hi",
    });

    expect(await clean.text).toBe("fine");
  });

  it("fails when the verdict cannot be recorded", async () => {
    const fake = fakeChats();

    const middleware = moderationMiddleware({
      chats: {
        ...fake.chats,
        moderation: {
          ...fake.chats.moderation,
          record: () =>
            AsyncResult.err({
              kind: "network",
              message: "down",
              status: 503,
            } as never),
        },
      },
      organizationId: "o1",
      check: () => Promise.resolve({ action: "flag", category: "x" }),
    });

    await expect(
      generateText({
        model: wrapLanguageModel({ model: model("x"), middleware }),
        prompt: "Hi",
      }),
    ).rejects.toSatisfy(
      (error) => error instanceof DbException && error.message === "down",
    );
  });
});

describe("catalogModelAuthorizer", () => {
  // SAFETY: the check reads only the organization.
  const run = { organizationId: "org-1" } as Parameters<
    ReturnType<typeof catalogModelAuthorizer>
  >[1];

  const chats = (ids: readonly string[] | undefined) => ({
    models: {
      allowed: () =>
        ids === undefined
          ? AsyncResult.err(dbError("unexpected", "down"))
          : AsyncResult.ok(ids.map((id) => ({ id }))),
    },
  });

  it("allows only the models the organization's catalog lists", async () => {
    // SAFETY: the double implements the one method the check calls.
    const check = catalogModelAuthorizer(chats(["openai/gpt-5"]) as never);

    expect(await check("openai/gpt-5", run)).toBe(true);
    expect(await check("other/model", run)).toBe(false);
  });

  it("fails closed when the catalog cannot be read", async () => {
    // SAFETY: the double implements the one method the check calls.
    const check = catalogModelAuthorizer(chats(undefined) as never);

    expect(await check("openai/gpt-5", run)).toBe(false);
  });

  it("asks for chats, an authorizer or an explicit opt-out", () => {
    expect(() => catalogModelAuthorizer(undefined)).toThrow(TypeError);
  });
});
