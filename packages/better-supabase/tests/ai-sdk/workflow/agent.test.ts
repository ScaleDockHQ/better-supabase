import { jsonSchema, tool } from "ai";
import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type {
  WorkflowAgentCheck,
  WorkflowAgentVerdict,
} from "../../../src/ai-sdk/workflow/index.ts";
import type { Agent } from "../../../src/blocks/agents/index.ts";

import {
  createWorkflowAgentRuntime,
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
