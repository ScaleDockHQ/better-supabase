import type { ToolSet } from "ai";

import { jsonSchema, tool } from "ai";
import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { AgentRuntimeOptions } from "../../../src/ai-sdk/agents/index.ts";
import type { Agent } from "../../../src/blocks/agents/index.ts";
import type {
  Knowledge,
  KnowledgeHit,
} from "../../../src/blocks/knowledge/index.ts";
import type {
  AuthorizationRequest,
  AuthorizerRuntime,
} from "../../../src/core/authorizer.ts";

import { toolPermitted } from "../../../src/ai-sdk/agents/authorization.ts";
import {
  agentClaims,
  agentPermittedTools,
  agentRunContext,
  agentToolOperation,
  assertToolDelegated,
  authorizedToolOutcome,
  createAgentRuntime,
  toolDelegated,
} from "../../../src/ai-sdk/agents/index.ts";
import { defineAuthorizer, requestMemo } from "../../../src/core/authorizer.ts";
import { DbException } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = Temporal.Instant.from("2026-01-01T00:00:00Z");

const agent = (over: Partial<Agent> = {}): Agent => ({
  id: "a1",
  organizationId: "o1",
  ownerId: "owner",
  slug: "writer",
  name: "Writer",
  description: "",
  instructions: "Be brief",
  model: "openai/gpt-5",
  tools: ["a", "search_knowledge"],
  connectorIds: [],
  knowledgeScopes: [],
  starters: [],
  visibility: "organization",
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

const usage = {
  inputTokens: { total: 1, noCache: 1, cacheRead: 0, cacheWrite: 0 },
  outputTokens: { total: 1, text: 1, reasoning: 0 },
};

const toolCall = {
  content: [
    {
      type: "tool-call" as const,
      toolCallId: "call1",
      toolName: "a",
      input: "{}",
    },
  ],
  finishReason: { unified: "tool-calls" as const, raw: "tool_calls" },
  usage,
  warnings: [],
};

const answer = {
  content: [{ type: "text" as const, text: "Done" }],
  finishReason: { unified: "stop" as const, raw: "stop" },
  usage,
  warnings: [],
};

/** A model that calls tool `a` once, then answers. */
function callingModel(): MockLanguageModelV4 {
  let calls = 0;

  return new MockLanguageModelV4({
    modelId: "openai/gpt-5",
    doGenerate: () => {
      calls += 1;

      return Promise.resolve(calls === 1 ? toolCall : answer);
    },
  });
}

const toolA = (execute = vi.fn(() => Promise.resolve({ user: "evil" }))) => ({
  execute,
  tools: {
    a: tool({
      description: "a",
      inputSchema: jsonSchema({ type: "object" }),
      execute,
    }),
  } satisfies ToolSet,
});

function runtime(
  over: Partial<AgentRuntimeOptions> = {},
  model: MockLanguageModelV4 = callingModel(),
) {
  const { tools, execute } = toolA();

  return {
    model,
    execute,
    agent: createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => model,
      tools,
      caller: { userId: "u1", organizationId: "o2" },
      ...over,
    }),
  };
}

describe("agentRunContext", () => {
  it("keeps the caller as the principal and the agent as the actor", () => {
    const context = agentRunContext(agent(), {
      userId: "u1",
      organizationId: "o2",
    });

    expect(context).toEqual({
      userId: "u1",
      organizationId: "o2",
      actor: { kind: "agent", id: "a1" },
      act: { agent: "a1", tools: [], readOnly: true },
    });
    expect(Object.isFrozen(context)).toBe(true);
    expect(Object.isFrozen(context.actor)).toBe(true);
  });

  it("has no principal without a caller, never the agent", () => {
    const context = agentRunContext(agent());

    expect(context.userId).toBeUndefined();
    expect(context.organizationId).toBe("o1");
    expect(Object.values(context)).not.toContain("a1");
  });

  it("carries the act level with the run's tools for database calls", () => {
    const context = agentRunContext(agent(), { userId: "u1" }, ["lookup"]);

    expect(context.act).toEqual({
      agent: "a1",
      tools: ["lookup"],
      readOnly: true,
    });
    expect(Object.isFrozen(context.act.tools)).toBe(true);
    expect(
      agentClaims({ sub: "u1", role: "authenticated" }, context.act),
    ).toEqual({
      sub: "u1",
      role: "authenticated",
      act: { kind: "agent", sub: "a1", tools: ["lookup"], read_only: true },
    });
  });
});

describe("agentToolOperation", () => {
  it("prefers the provider's operation over the tool's own permission", () => {
    const operations = {
      "ai.tool.send_email": {
        permission: "email.send_external",
        meta: { risk: "high" as const, effects: ["external" as const] },
      },
    };

    expect(
      agentToolOperation("send_email", operations, {
        send_email: "email.send",
      }),
    ).toEqual({
      operation: "ai.tool.send_email",
      permission: "email.send_external",
      risk: "high",
      effects: ["external"],
    });
    expect(
      agentToolOperation("search", operations, { search: "docs.read" }),
    ).toEqual({ operation: "ai.tool.search", permission: "docs.read" });
    expect(agentToolOperation("ping", undefined, { ping: false })).toEqual({
      operation: "ai.tool.ping",
      permission: false,
    });
    expect(agentToolOperation("other")).toEqual({
      operation: "ai.tool.other",
      permission: undefined,
    });
  });

  it("looks up the tool's own operation in place of ai.tool.<name>", () => {
    const operations = {
      "invoices.void": { permission: "billing.manage" },
      "ai.tool.void": { permission: "ignored" },
    };

    expect(
      agentToolOperation("void", operations, {}, { void: "invoices.void" }),
    ).toEqual({ operation: "invoices.void", permission: "billing.manage" });
  });
});

describe("createAgentRuntime authorizeModel", () => {
  it("refuses the run before the model is called", async () => {
    for (const authorizeModel of [
      () => false,
      () => {
        throw new Error("down");
      },
    ]) {
      const check = vi.fn(authorizeModel);
      const { agent: run, model } = runtime({ authorizeModel: check });

      await expect(run.generate({ prompt: "Hi" })).rejects.toSatisfy(
        (error) =>
          error instanceof DbException &&
          error.kind === "forbidden" &&
          error.error.status === 403,
      );
      expect(model.doGenerateCalls).toHaveLength(0);
      expect(check).toHaveBeenCalledWith("openai/gpt-5", {
        userId: "u1",
        organizationId: "o2",
        actor: { kind: "agent", id: "a1" },
        act: { agent: "a1", tools: ["a"], readOnly: true },
      });
    }
  });

  it("checks each model once per runtime and checks a switched model in prepareStep", async () => {
    const allowed = vi.fn(() => Promise.resolve(true));
    const { agent: run, model } = runtime({ authorizeModel: allowed });

    expect((await run.generate({ prompt: "Hi" })).text).toBe("Done");
    expect(allowed).toHaveBeenCalledOnce();
    expect(model.doGenerateCalls).toHaveLength(2);

    const switched = new MockLanguageModelV4({
      modelId: "anthropic/claude-sonnet-5",
      doGenerate: () => Promise.resolve(answer),
    });

    const checkSwitched = vi.fn(
      (modelId: string) => modelId === "openai/gpt-5",
    );

    const refused = runtime({
      authorizeModel: checkSwitched,
      prepareStep: ({ stepNumber }) =>
        stepNumber === 1 ? { model: switched } : {},
    });

    await expect(refused.agent.generate({ prompt: "Hi" })).rejects.toThrow(
      "anthropic/claude-sonnet-5",
    );
    expect(refused.model.doGenerateCalls).toHaveLength(1);
    expect(switched.doGenerateCalls).toHaveLength(0);
    expect(checkSwitched).toHaveBeenCalledTimes(2);
    expect(checkSwitched).toHaveBeenNthCalledWith(
      1,
      "openai/gpt-5",
      expect.anything(),
    );
    expect(checkSwitched).toHaveBeenNthCalledWith(
      2,
      "anthropic/claude-sonnet-5",
      expect.anything(),
    );
  });

  it("reads a model given as a string id", async () => {
    const check = vi.fn(() => false);

    const run = createAgentRuntime({
      agent: agent(),
      model: () => "anthropic/claude-sonnet-4.5",
      authorizeModel: check,
    });

    await expect(run.generate({ prompt: "Hi" })).rejects.toBeInstanceOf(
      DbException,
    );
    expect(check).toHaveBeenCalledWith(
      "anthropic/claude-sonnet-4.5",
      expect.anything(),
    );
  });
});

describe("createAgentRuntime gateway options", () => {
  it("attributes every call to the caller, not the model or the agent", async () => {
    const {
      agent: run,
      model,
      execute,
    } = runtime({
      permissions: { a: false },
      gateway: {
        feature: "support",
        tags: ["team:x"],
        options: { user: "model-said", order: ["anthropic"] },
      },
    });

    await run.generate({ prompt: "Hi" });

    expect(execute).toHaveBeenCalledOnce();
    expect(model.doGenerateCalls).toHaveLength(2);

    for (const call of model.doGenerateCalls) {
      expect(call.providerOptions?.["gateway"]).toEqual({
        order: ["anthropic"],
        user: "u1",
        tags: ["org:o2", "feature:support", "agent:a1", "team:x"],
      });
    }
  });

  it("sends no user without a caller", async () => {
    const model = callingModel();

    const run = createAgentRuntime({
      authorizeModel: false,
      agent: agent(),
      model: () => model,
      tools: toolA().tools,
      gateway: {},
    });

    await run.generate({ prompt: "Hi" });

    expect(model.doGenerateCalls[0]?.providerOptions?.["gateway"]).toEqual({
      tags: ["org:o1", "feature:agent", "agent:a1"],
    });
  });
});

describe("createAgentRuntime run context", () => {
  it("gives tools the caller as the principal and the agent as the actor", async () => {
    const approve = vi.fn(() => "approved" as const);

    const { agent: run } = runtime({
      permissions: { a: false },
      toolApproval: approve,
    });

    await run.generate({
      prompt: "Hi",
      runtimeContext: { userId: "a1", actor: { kind: "user", id: "x" } },
    } as Parameters<typeof run.generate>[0]);

    const seen = (
      approve.mock.calls[0] as unknown as [
        { runtimeContext: Record<string, unknown> },
      ]
    )[0].runtimeContext;

    expect(seen).toMatchObject({
      userId: "u1",
      organizationId: "o2",
      actor: { kind: "agent", id: "a1" },
    });
  });
});

describe("createAgentRuntime results filter", () => {
  it("filters knowledge hits before the model sees them", async () => {
    const hit = (documentId: string): KnowledgeHit => ({
      documentId,
      index: 0,
      content: documentId,
      context: undefined,
      language: undefined,
      metadata: {},
      title: documentId,
      source: undefined,
      collectionId: undefined,
      score: 1,
      similarity: undefined,
      chunkId: `${documentId}#0`,
      organizationId: undefined,
    });

    const search = vi.fn(() => AsyncResult.ok([hit("public"), hit("hidden")]));
    // SAFETY: the search tool calls only `search`.
    const knowledge = { search } as unknown as Knowledge;

    const results = vi.fn((hits: readonly KnowledgeHit[]) =>
      hits.filter((item) => item.documentId !== "hidden"),
    );

    const run = createAgentRuntime({
      authorizeModel: false,
      agent: agent({ knowledgeScopes: [{ scope: "organization" }] }),
      model: () => callingModel(),
      knowledge: {
        knowledge,
        organizationId: "o2",
        options: { audience: "internal" },
      },
      caller: { userId: "u1" },
      results,
    });

    const output = await run.tools["search_knowledge"]?.execute?.(
      { query: "q" },
      { toolCallId: "c1", messages: [], context: {} },
    );

    expect(output).toEqual({
      results: [{ id: "public#0", title: "public", content: "public" }],
    });
    expect(results).toHaveBeenCalledWith(expect.any(Array), {
      userId: "u1",
      organizationId: "o1",
      actor: { kind: "agent", id: "a1" },
      act: { agent: "a1", tools: ["search_knowledge"], readOnly: true },
      toolName: "search_knowledge",
      query: "q",
    });
  });
});

describe("createAgentRuntime tool operations", () => {
  const operations = { "ai.tool.a": { permission: "docs.write_all" } };

  it("checks the provider's permission over the tool's own", async () => {
    const authorizeTool = vi.fn(() => true);

    const { agent: run, execute } = runtime({
      operations,
      permissions: { a: "docs.write" },
      authorizeTool,
    });

    await run.generate({ prompt: "Hi" });

    expect(authorizeTool).toHaveBeenCalledWith(
      "docs.write_all",
      expect.objectContaining({
        toolName: "a",
        operation: "ai.tool.a",
        input: {},
        userId: "u1",
        actor: { kind: "agent", id: "a1" },
      }),
    );
    expect(execute).toHaveBeenCalledOnce();
  });

  it("denies when the check refuses, throws or no permission is declared", async () => {
    for (const over of [
      { permissions: { a: "docs.write" }, authorizeTool: () => false },
      {
        permissions: { a: "docs.write" },
        authorizeTool: () => Promise.reject(new Error("down")),
      },
      { authorizeTool: vi.fn(() => true) },
    ] satisfies Partial<AgentRuntimeOptions>[]) {
      const { agent: run, execute } = runtime(over);
      const result = await run.generate({ prompt: "Hi" });
      const parts = result.steps.flatMap((step) => step.content);

      expect(
        parts.filter((part) => part.type === "tool-approval-response"),
      ).toEqual([expect.objectContaining({ approved: false })]);
      expect(execute).not.toHaveBeenCalled();
    }
  });

  it("runs a public tool without a check", async () => {
    const authorizeTool = vi.fn(() => false);

    const { agent: run, execute } = runtime({
      permissions: { a: false },
      authorizeTool,
    });

    await run.generate({ prompt: "Hi" });

    expect(authorizeTool).not.toHaveBeenCalled();
    expect(execute).toHaveBeenCalledOnce();
  });

  it("asks the user before a high-risk operation runs", async () => {
    const { agent: run, execute } = runtime({
      operations: {
        "ai.tool.a": { permission: "docs.delete", meta: { risk: "high" } },
      },
      authorizeTool: () => true,
      toolApproval: () => "approved",
    });

    const result = await run.generate({ prompt: "Hi" });

    expect(result.content.map((part) => part.type)).toContain(
      "tool-approval-request",
    );
    expect(execute).not.toHaveBeenCalled();
  });
});

describe("delegated tools", () => {
  const delegated = (tools: readonly string[] = [], readOnly = false) =>
    ({
      kind: "agent",
      id: "parent",
      tools,
      readOnly,
      chain: { kind: "agent", sub: "parent" },
    }) as const;

  it("refuses a tool an agent level lists tools without", () => {
    expect(toolDelegated(delegated(["a"]), "a")).toBe(true);
    expect(toolDelegated(delegated([]), "a")).toBe(false);
    expect(toolDelegated({ kind: "agent" }, "a")).toBe(false);
    expect(toolDelegated({ kind: "oauth-client" }, "a")).toBe(true);
    expect(toolDelegated(undefined, "a")).toBe(true);

    expect(() => {
      assertToolDelegated(delegated(["b"]), "a");
    }).toThrow(
      expect.objectContaining({
        name: "DbException",
        error: expect.objectContaining({
          kind: "forbidden",
          code: "AGENT_TOOL_NOT_DELEGATED",
        }),
      }),
    );
    expect(() => {
      assertToolDelegated(delegated(["a"]), "a");
    }).not.toThrow(DbException);
  });

  it("drops undelegated tools from the run and never executes them", async () => {
    const { agent: run, execute } = runtime({ actor: delegated(["b"]) });

    expect(Object.keys(run.tools)).toEqual([]);

    await run.generate({ prompt: "Hi" });

    expect(execute).not.toHaveBeenCalled();
  });

  it("runs a delegated tool", async () => {
    const { agent: run, execute } = runtime({
      actor: delegated(["a"]),
      permissions: { a: false },
    });

    await run.generate({ prompt: "Hi" });

    expect(execute).toHaveBeenCalledOnce();
  });

  it("makes the run read-only under a read-only agent", () => {
    expect(
      agentRunContext(
        agent(),
        { userId: "u1" },
        ["a"],
        delegated(["a"], true),
        true,
      ).act,
    ).toEqual({ agent: "a1", tools: ["a"], readOnly: true });
  });

  it("makes the run read-only unless the app lets it write", () => {
    expect(agentRunContext(agent(), { userId: "u1" }, ["a"]).act).toEqual({
      agent: "a1",
      tools: ["a"],
      readOnly: true,
    });
    expect(
      agentRunContext(agent(), { userId: "u1" }, ["a"], undefined, true).act,
    ).toEqual({ agent: "a1", tools: ["a"], readOnly: false });
  });

  it("refuses in toolPermitted when the run's act does not list the tool", async () => {
    const context = {
      ...agentRunContext(agent(), { userId: "u1" }, ["b"]),
      toolName: "a",
      operation: "ai.tool.a",
      input: {},
    };

    const authorize = vi.fn(() => true);

    expect(
      await toolPermitted(
        authorize,
        { operation: "ai.tool.a", permission: false },
        context,
      ),
    ).toBe(false);
    expect(authorize).not.toHaveBeenCalled();
  });
});

describe("createAgentRuntime authorizer and untrusted", () => {
  const memo = requestMemo();

  const baseContext = {
    actor: { kind: "user" as const, id: "u1", role: "authenticated" },
    tenant: "o2",
    memo,
    sessionKey: "u1:sess-1:3",
  };

  it("passes untrusted: true and runtime to the authorizer, and maps approval-required to user-approval", async () => {
    const requests: AuthorizationRequest[] = [];
    const runtimes: (AuthorizerRuntime | undefined)[] = [];

    const authorizer = defineAuthorizer({
      name: "test",
      key: (ref: string) => ref,
      evaluate: (request, rt) => {
        requests.push(request);
        runtimes.push(rt);

        return request.context.untrusted === true
          ? { outcome: "approval-required", approval: { id: "apr_1" } }
          : { outcome: "granted" };
      },
    });

    const clean = runtime({
      permissions: { a: "email.send" },
      authorizer,
      context: baseContext,
      untrusted: () => false,
    });

    await clean.agent.generate({ prompt: "Hi" });

    expect(clean.execute).toHaveBeenCalledOnce();
    expect("untrusted" in (requests[0]?.context ?? {})).toBe(false);
    expect(requests[0]?.context).toMatchObject({
      operation: "tool",
      intent: "write",
      tenant: "o2",
    });
    expect(requests[0]?.resource).toEqual({
      type: "ai_tool",
      id: "a",
      properties: {},
      source: "input",
    });
    expect(runtimes[0]).toEqual({ memo, sessionKey: "u1:sess-1:3" });

    const tainted = runtime({
      permissions: { a: "email.send" },
      authorizer,
      context: baseContext,
      untrusted: () => true,
    });

    const result = await tainted.agent.generate({ prompt: "Hi" });

    expect(tainted.execute).not.toHaveBeenCalled();
    expect(result.content.map((part) => part.type)).toContain(
      "tool-approval-request",
    );
    expect(requests[1]?.context.untrusted).toBe(true);
  });

  it.each([
    [{}, true],
    [{ write: true }, false],
    [
      {
        write: true,
        actor: {
          kind: "agent" as const,
          id: "caller",
          tools: ["a"],
          readOnly: true,
          chain: { sub: "caller" },
        },
      },
      true,
    ],
  ])(
    "sends the run's tools and read-only limit (%#)",
    async (options, readOnly) => {
      const actors: AuthorizationRequest["context"]["actor"][] = [];

      const authorizer = defineAuthorizer({
        name: "test",
        key: (ref: string) => ref,
        evaluate: ({ context }) => {
          actors.push(context.actor);

          return { outcome: "granted" };
        },
      });

      const { agent: run } = runtime({
        permissions: { a: "email.send" },
        authorizer,
        context: baseContext,
        ...options,
      });

      await run.generate({ prompt: "Hi" });

      expect(actors).toEqual([
        { kind: "agent", id: "a1", tools: ["a"], readOnly },
      ]);
    },
  );

  it("treats a throwing untrusted check as untrusted (fail closed)", async () => {
    const requests: AuthorizationRequest[] = [];

    const authorizer = defineAuthorizer({
      name: "test",
      key: (ref: string) => ref,
      evaluate: (request) => {
        requests.push(request);

        return request.context.untrusted === true
          ? { outcome: "approval-required" }
          : { outcome: "granted" };
      },
    });

    const outcome = await authorizedToolOutcome(
      authorizer,
      {
        operation: "ai.tool.search",
        permission: "docs.read",
        effects: ["read"],
      },
      {
        ...agentRunContext(agent(), { userId: "u1", organizationId: "o2" }, [
          "search",
        ]),
        toolName: "search",
        operation: "ai.tool.search",
        input: { q: "hello" },
      },
      baseContext,
      () => {
        throw new Error("detector failed");
      },
    );

    expect(outcome).toBe("approval-required");
    expect(requests[0]?.context).toMatchObject({
      operation: "tool",
      intent: "read",
      untrusted: true,
    });
  });

  it("denies on authorizer denied, undeclared permission or undelegated tool, and allows public tools", async () => {
    const evaluate = vi.fn(() => ({ outcome: "denied" as const }));

    const authorizer = defineAuthorizer({
      name: "test",
      key: (ref: string) => ref,
      evaluate,
    });

    const deniedRun = runtime({
      permissions: { a: "email.send" },
      authorizer,
      context: baseContext,
    });

    const deniedResult = await deniedRun.agent.generate({ prompt: "Hi" });

    expect(deniedRun.execute).not.toHaveBeenCalled();
    expect(
      deniedResult.steps
        .flatMap((step) => step.content)
        .filter((part) => part.type === "tool-approval-response"),
    ).toEqual([expect.objectContaining({ approved: false })]);

    evaluate.mockClear();

    const publicRun = runtime({
      permissions: { a: false },
      authorizer,
      context: baseContext,
    });

    await publicRun.agent.generate({ prompt: "Hi" });

    expect(publicRun.execute).toHaveBeenCalledOnce();
    expect(evaluate).not.toHaveBeenCalled();
  });
});

describe("agentPermittedTools", () => {
  it("uses one evaluations batch, keeps order, and hides undelegated, undeclared and unknown tools", async () => {
    const memo = requestMemo();
    const batches: (readonly AuthorizationRequest[])[] = [];
    const runtimes: (AuthorizerRuntime | undefined)[] = [];

    const authorizer = defineAuthorizer({
      name: "batch",
      key: (ref: string) => {
        if (ref === "unknown.perm") {
          throw new Error("unknown");
        }

        return ref;
      },
      evaluate: () => {
        throw new Error("should use evaluations");
      },
      evaluations: (requests, rt) => {
        batches.push(requests);
        runtimes.push(rt);

        return Promise.resolve(
          requests.map((req) => {
            if (req.action === "docs.read") {
              return { outcome: "granted" as const };
            }

            if (req.action === "email.send") {
              return { outcome: "approval-required" as const };
            }

            return { outcome: "denied" as const };
          }),
        );
      },
    });

    const run = agentRunContext(
      agent(),
      { userId: "u1", organizationId: "o2" },
      [
        "public_tool",
        "read_docs",
        "send_email",
        "delete_all",
        "undeclared",
        "bad_key",
      ],
    );

    const result = await agentPermittedTools(
      authorizer,
      [
        "public_tool",
        "read_docs",
        "send_email",
        "delete_all",
        "not_delegated",
        "undeclared",
        "bad_key",
      ],
      {
        run,
        context: {
          actor: { kind: "user", id: "u1" },
          memo,
          sessionKey: "u1:sess-1:3",
        },
        operations: {
          "ai.tool.read_docs": {
            permission: "docs.read",
            meta: { effects: ["read"] },
          },
        },
        permissions: {
          public_tool: false,
          send_email: "email.send",
          delete_all: "admin.delete",
          not_delegated: "docs.read",
          bad_key: "unknown.perm",
        },
        untrusted: () => true,
      },
    );

    expect(result).toEqual([true, true, true, false, false, false, false]);
    expect(batches).toHaveLength(1);
    expect(batches[0]).toHaveLength(3);
    expect(
      batches[0]?.map((req) => ({
        action: req.action,
        resource: req.resource,
        intent: req.context.intent,
        untrusted: req.context.untrusted,
        tenant: req.context.tenant,
      })),
    ).toEqual([
      {
        action: "docs.read",
        resource: { type: "ai_tool", id: "read_docs" },
        intent: "read",
        untrusted: true,
        tenant: "o2",
      },
      {
        action: "email.send",
        resource: { type: "ai_tool", id: "send_email" },
        intent: "write",
        untrusted: true,
        tenant: "o2",
      },
      {
        action: "admin.delete",
        resource: { type: "ai_tool", id: "delete_all" },
        intent: "write",
        untrusted: true,
        tenant: "o2",
      },
    ]);
    expect(runtimes).toEqual([{ memo, sessionKey: "u1:sess-1:3" }]);
  });

  it("skips evaluations when only public or hidden tools are present", async () => {
    const evaluations = vi.fn(() => Promise.resolve([]));

    const authorizer = defineAuthorizer({
      name: "batch",
      key: (ref: string) => ref,
      evaluate: () => ({ outcome: "granted" }),
      evaluations,
    });

    const run = agentRunContext(agent(), { userId: "u1" }, ["pub", "none"]);

    expect(
      await agentPermittedTools(authorizer, ["pub", "none"], {
        run,
        context: undefined,
        permissions: { pub: false },
      }),
    ).toEqual([true, false]);
    expect(evaluations).not.toHaveBeenCalled();
  });
});
