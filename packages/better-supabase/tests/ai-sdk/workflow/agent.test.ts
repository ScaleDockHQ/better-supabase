import { jsonSchema, tool } from "ai";
import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type {
  WorkflowAgentCheck,
  WorkflowAgentVerdict,
} from "../../../src/ai-sdk/workflow/index.ts";
import type { Agent } from "../../../src/blocks/agents/index.ts";

import { agentRunContext } from "../../../src/ai-sdk/agents/index.ts";
import {
  createWorkflowAgentRuntime,
  rebuildTools,
  toolManifest,
  workflowAgentCheck,
} from "../../../src/ai-sdk/workflow/index.ts";
import { DbException } from "../../../src/core/db-exception.ts";

const AT = Temporal.Instant.from("2026-01-01T00:00:00Z");

const agent: Agent = {
  id: "a1",
  organizationId: "o1",
  ownerId: "u1",
  slug: "writer",
  name: "Writer",
  description: "",
  instructions: "Be brief",
  model: "openai/gpt-5",
  tools: ["a", "b", "c"],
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
};

const echo = (name: string) =>
  tool({
    description: name,
    inputSchema: jsonSchema({ type: "object" }),
    execute: () => Promise.resolve(name),
  });

type Check = (check: WorkflowAgentCheck) => Promise<WorkflowAgentVerdict>;

/** The agent's `toolApproval`, which `WorkflowAgent` keeps private. */
const approvalOf = (
  runtime: object,
): ((options: unknown) => Promise<unknown>) =>
  (runtime as { toolApproval: (options: unknown) => Promise<unknown> })
    .toolApproval;

/** The agent's `prepareStep`, which `WorkflowAgent` keeps private. */
const prepareStepOf = (
  runtime: object,
): ((step: unknown) => Promise<unknown>) =>
  (runtime as { prepareStep: (step: unknown) => Promise<unknown> }).prepareStep;

const call = (toolName: string) => ({
  toolCall: {
    type: "tool-call",
    toolCallId: `call-${toolName}`,
    toolName,
    input: { q: 1 },
  },
  tools: {},
  toolsContext: {},
  runtimeContext: {},
  messages: [{ role: "user", content: "hi" }],
});

const toolCheck = (toolName: string): WorkflowAgentCheck => ({
  kind: "tool",
  toolCall: { toolCallId: `call-${toolName}`, toolName, input: { q: 1 } },
  messages: [{ role: "user", content: "hi" }],
});

describe("createWorkflowAgentRuntime", () => {
  it("keeps the tools the tenant allows and signs approvals", () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: () => Promise.resolve({ kind: "model", allowed: true }),
      model: () => new MockLanguageModelV4(),
      tools: { a: echo("a"), b: echo("b"), c: echo("c") },
      permissions: { a: false, b: false },
      policies: { a: "auto", b: "ask", c: "deny" },
      toolApprovalSecret: { environmentVariable: "AI_APPROVAL_SECRET" },
    });

    expect(runtime.id).toBe("a1");
    expect(Object.keys(runtime.tools)).toEqual(["a", "b"]);
    expect(runtime.tools["b"]).not.toHaveProperty("needsApproval");
  });

  it("asks the app's step about a tool call and answers with its verdict", async () => {
    const check = vi.fn<Check>(() =>
      Promise.resolve({ kind: "tool", status: "user-approval" }),
    );

    const runtime = createWorkflowAgentRuntime({
      agent,
      check,
      model: () => new MockLanguageModelV4(),
      tools: { a: echo("a") },
    });

    expect(await approvalOf(runtime)(call("a"))).toBe("user-approval");
    expect(check.mock.calls).toEqual([[toolCheck("a")]]);
  });

  it("denies a tool call when the step answers about something else", async () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: () => Promise.resolve({ kind: "model", allowed: true }),
      model: () => new MockLanguageModelV4(),
      tools: { a: echo("a") },
    });

    expect(await approvalOf(runtime)(call("a"))).toEqual({
      type: "denied",
      reason: "The tool approval check failed",
    });
  });

  it("asks the app's step about a model once", async () => {
    const check = vi.fn<Check>(() =>
      Promise.resolve({ kind: "model", allowed: true }),
    );

    const model = new MockLanguageModelV4({ modelId: "openai/gpt-5" });

    const runtime = createWorkflowAgentRuntime({
      agent,
      check,
      model: () => model,
    });

    const prepareStep = prepareStepOf(runtime);

    expect(await prepareStep({ model })).toEqual({});
    expect(await prepareStep({ model })).toEqual({});
    expect(await prepareStep({ model: "openai/gpt-5-mini" })).toEqual({});

    expect(check.mock.calls).toEqual([
      [{ kind: "model", modelId: "openai/gpt-5" }],
      [{ kind: "model", modelId: "openai/gpt-5-mini" }],
    ]);
  });

  it("checks the agent's model when a step names a model factory", async () => {
    const check = vi.fn<Check>(() =>
      Promise.resolve({ kind: "model", allowed: true }),
    );

    const runtime = createWorkflowAgentRuntime({
      agent,
      check,
      model: () => "openai/gpt-5",
    });

    await prepareStepOf(runtime)({ model: () => Promise.resolve({}) });

    expect(check.mock.calls).toEqual([
      [{ kind: "model", modelId: "openai/gpt-5" }],
    ]);
  });

  it("refuses the run when the step refuses the model", async () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: () => Promise.resolve({ kind: "model", allowed: false }),
      model: () => "openai/gpt-5",
    });

    const refused = await prepareStepOf(runtime)({
      model: "openai/gpt-5",
    }).catch((error: unknown) => error);

    expect(refused).toBeInstanceOf(DbException);
    expect((refused as DbException).error).toMatchObject({
      kind: "forbidden",
      code: "AI_MODEL_NOT_ALLOWED",
    });
  });
});

describe("createWorkflowAgentRuntime options", () => {
  const allowed: Check = () =>
    Promise.resolve({ kind: "model", allowed: true });

  /** The settings `WorkflowAgent` keeps private. */
  const privateOf = (runtime: object) =>
    runtime as {
      instructions: unknown;
      toolOrder: unknown;
      toolCallConcurrency: unknown;
      telemetry: unknown;
      prepareCall: (call: unknown) => Promise<Record<string, unknown>>;
    };

  it("runs the app's prepareStep after the model check and checks the model it picks", async () => {
    const check = vi.fn<Check>(allowed);
    const prepareStep = vi.fn(() => ({ model: "openai/gpt-5-mini" }));

    const runtime = createWorkflowAgentRuntime({
      agent,
      check,
      model: () => "openai/gpt-5",
      prepareStep,
    });

    const step = { model: "openai/gpt-5", messages: [] };

    expect(await prepareStepOf(runtime)(step)).toEqual({
      model: "openai/gpt-5-mini",
    });
    expect(prepareStep).toHaveBeenCalledWith(step);
    expect(check.mock.calls).toEqual([
      [{ kind: "model", modelId: "openai/gpt-5" }],
      [{ kind: "model", modelId: "openai/gpt-5-mini" }],
    ]);
  });

  it("refuses a model the app's prepareStep picks and the check refuses", async () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: (asked) =>
        Promise.resolve({
          kind: "model",
          allowed: asked.kind === "model" && asked.modelId === "openai/gpt-5",
        }),
      model: () => "openai/gpt-5",
      prepareStep: () => ({ model: "openai/o9" }),
    });

    await expect(
      prepareStepOf(runtime)({ model: "openai/gpt-5" }),
    ).rejects.toBeInstanceOf(DbException);
  });

  it("accepts a prepareStep that returns nothing", async () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: allowed,
      model: () => "openai/gpt-5",
      prepareStep: () => undefined,
    });

    expect(await prepareStepOf(runtime)({ model: "openai/gpt-5" })).toEqual({});
  });

  it("keeps the caller's context and the gateway attribution over the app's prepareCall", async () => {
    const runtime = createWorkflowAgentRuntime({
      agent,
      check: allowed,
      model: () => "openai/gpt-5",
      caller: { userId: "u1", organizationId: "o1" },
      gateway: { chatId: "chat1" },
      promptCache: true,
      prepareCall: () => ({
        temperature: 0,
        runtimeContext: agentRunContext(agent, {
          userId: "forged",
          organizationId: "forged",
        }),
        providerOptions: { gateway: { order: ["anthropic"] } },
      }),
    });

    const prepared = await privateOf(runtime).prepareCall({
      runtimeContext: {},
      providerOptions: undefined,
    });

    expect(prepared).toMatchObject({
      temperature: 0,
      runtimeContext: { organizationId: "o1", userId: "u1" },
      providerOptions: {
        gateway: {
          order: ["anthropic"],
          user: "u1",
          caching: "auto",
          sessionId: "chat:chat1",
        },
      },
    });
  });

  it("passes the settings, the telemetry and the prompt cache to the agent", () => {
    const integration = { onStart: () => undefined };

    const runtime = createWorkflowAgentRuntime({
      agent,
      check: allowed,
      model: () => "openai/gpt-5",
      tools: { b: echo("b"), a: echo("a"), c: echo("c") },
      policies: { a: "auto", b: "auto", c: "auto" },
      instructions: "Follow the rules",
      promptCache: { toolOrder: ["b", "a"] },
      settings: { toolCallConcurrency: 2 },
      telemetry: { integrations: [integration] },
    });

    const marker = { anthropic: { cacheControl: { type: "ephemeral" } } };
    const own = privateOf(runtime);

    expect(own.toolCallConcurrency).toBe(2);
    expect(own.toolOrder).toEqual(["b", "a"]);
    expect(own.telemetry).toEqual({
      functionId: "agent:a1",
      integrations: [integration],
    });
    expect(own.instructions).toMatchObject([
      { role: "system", content: "Follow the rules", providerOptions: marker },
      { role: "system", content: "Be brief" },
    ]);
    expect(runtime.tools["a"]).toMatchObject({ providerOptions: marker });
    expect(runtime.tools["b"]).not.toHaveProperty("providerOptions.anthropic");
  });

  it("takes the tools a manifest was rebuilt into", async () => {
    const manifest = await toolManifest(
      { a: echo("a"), b: echo("b") },
      { toolOrder: ["b"] },
    );

    const rebuilt = rebuildTools(manifest, {
      execute: (entry) => () => Promise.resolve(entry.name),
    });

    const runtime = createWorkflowAgentRuntime({
      agent,
      check: allowed,
      model: () => "openai/gpt-5",
      tools: rebuilt.tools,
      policies: { a: "auto", b: "auto" },
      promptCache: { toolOrder: rebuilt.toolOrder },
    });

    expect(Object.keys(runtime.tools).toSorted()).toEqual(["a", "b"]);
    expect(privateOf(runtime).toolOrder).toEqual(["b", "a"]);
  });
});

describe("workflowAgentCheck", () => {
  it("asks for the tenant's ask tools", async () => {
    const options = {
      agent,
      authorizeModel: false,
      tools: { a: echo("a"), b: echo("b"), c: echo("c") },
      permissions: { a: false, b: false },
      policies: { a: "auto", b: "ask", c: "deny" },
    } as const;

    expect(await workflowAgentCheck(options, toolCheck("a"))).toEqual({
      kind: "tool",
      status: "not-applicable",
    });
    expect(await workflowAgentCheck(options, toolCheck("b"))).toEqual({
      kind: "tool",
      status: "user-approval",
    });
  });

  it("runs the app's check, composed with the permission check", async () => {
    const seen: unknown[] = [];

    const options = {
      agent,
      authorizeModel: false as const,
      tools: { a: echo("a"), b: echo("b") },
      permissions: { a: false as const, b: false as const },
      toolApproval: (asked: {
        toolCall: { toolName: string; toolCallId: string; input: unknown };
        messages: unknown;
      }) => {
        seen.push([asked.toolCall.toolCallId, asked.messages]);

        return asked.toolCall.toolName === "a"
          ? ({ type: "denied", reason: "nope" } as const)
          : ("user-approval" as const);
      },
    };

    expect(await workflowAgentCheck(options, toolCheck("a"))).toEqual({
      kind: "tool",
      status: { type: "denied", reason: "nope" },
    });
    expect(await workflowAgentCheck(options, toolCheck("b"))).toEqual({
      kind: "tool",
      status: "user-approval",
    });
    expect(seen).toEqual([
      ["call-a", [{ role: "user", content: "hi" }]],
      ["call-b", [{ role: "user", content: "hi" }]],
    ]);
  });

  it("denies a tool without a permission or an authorizer", async () => {
    expect(
      await workflowAgentCheck(
        { agent, authorizeModel: false, tools: { a: echo("a") } },
        toolCheck("a"),
      ),
    ).toMatchObject({ kind: "tool", status: { type: "denied" } });
  });

  it("answers whether the app allows the model", async () => {
    const authorizeModel = vi.fn((modelId: string) =>
      Promise.resolve(modelId === "openai/gpt-5"),
    );

    expect(
      await workflowAgentCheck(
        { agent, authorizeModel },
        { kind: "model", modelId: "openai/gpt-5" },
      ),
    ).toEqual({ kind: "model", allowed: true });
    expect(
      await workflowAgentCheck(
        { agent, authorizeModel },
        { kind: "model", modelId: "other/model" },
      ),
    ).toEqual({ kind: "model", allowed: false });
    expect(authorizeModel.mock.calls.map(([modelId]) => modelId)).toEqual([
      "openai/gpt-5",
      "other/model",
    ]);
  });

  it("allows every model when the app turned the check off", async () => {
    expect(
      await workflowAgentCheck(
        { agent, authorizeModel: false },
        { kind: "model", modelId: "other/model" },
      ),
    ).toEqual({ kind: "model", allowed: true });
  });
});
