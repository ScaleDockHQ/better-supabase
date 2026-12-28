import type { ModelMessage, ToolApprovalStatus, ToolSet } from "ai";

import { WorkflowAgent } from "@ai-sdk/workflow";
import { isStepCount } from "ai";

import type {
  AgentRuntimeOptions,
  AgentToolApprovalFunction,
} from "../agents/agents.ts";
import type { AgentRunContext } from "../agents/authorization.ts";

import { DbException } from "../../core/db-exception.ts";
import { agentRuntimeParts } from "../agents/agents.ts";
import { modelIdOf, modelNotAllowed } from "../agents/authorization.ts";

/** The `createAgentRuntime` options a `WorkflowAgent` has no setting for. */
export type WorkflowOmittedOptions =
  | "compact"
  | "prepareCall"
  | "prepareStep"
  | "settings"
  | "telemetry"
  | "toolApprovalSecret";

/**
 * The `createAgentRuntime` options that check a model or a tool call. A
 * workflow replays its own code, so `workflowAgentCheck` takes them in a step.
 */
export type WorkflowCheckOptions =
  | "authorizeModel"
  | "authorizeTool"
  | "authorizer"
  | "chats"
  | "context"
  | "onDecision"
  | "toolApproval"
  | "untrusted";

/** The tool call a check is about, as it crosses into the step. */
export interface WorkflowToolCall {
  readonly toolCallId: string;
  readonly toolName: string;
  readonly input: unknown;
}

/** What the workflow asks the app's check step. */
export type WorkflowAgentCheck =
  | { readonly kind: "model"; readonly modelId: string }
  | {
      readonly kind: "tool";
      readonly toolCall: WorkflowToolCall;
      /** The messages the model got before it made the call. */
      readonly messages: readonly ModelMessage[];
    };

/** What the app's check step answers. */
export type WorkflowAgentVerdict =
  | { readonly kind: "model"; readonly allowed: boolean }
  | {
      readonly kind: "tool";
      readonly status: Exclude<ToolApprovalStatus, undefined>;
    };

export interface WorkflowAgentRuntimeOptions extends Omit<
  AgentRuntimeOptions,
  WorkflowCheckOptions | WorkflowOmittedOptions
> {
  /**
   * The app's step function (`"use step"`) that runs `workflowAgentCheck`. The
   * workflow records its answer, so a replay reads the recorded answer and does
   * not ask the authorizer again.
   */
  readonly check: (check: WorkflowAgentCheck) => Promise<WorkflowAgentVerdict>;
  /**
   * The environment variable that holds the HMAC secret for tool approvals
   * (`experimental_toolApprovalSecret`). Only the name crosses workflow
   * boundaries.
   */
  readonly toolApprovalSecret?: { readonly environmentVariable: string };
}

/** The options of the checks, built inside the step that runs them. */
export type WorkflowAgentCheckOptions = Omit<
  AgentRuntimeOptions,
  WorkflowOmittedOptions | "model" | "stopWhen"
>;

const CHECK_FAILED = {
  type: "denied",
  reason: "The tool approval check failed",
} as const;

/**
 * Answers one check of a workflow agent: the model check (`authorizeModel`, by
 * default the tenant's model catalog) or the tool-call check of
 * `createAgentRuntime` (delegation, permission, the app's `toolApproval`, then
 * the tenant's `ask` tools). Call it from a step function and pass that
 * function to `createWorkflowAgentRuntime` as `check`.
 */
export async function workflowAgentCheck(
  options: WorkflowAgentCheckOptions,
  check: WorkflowAgentCheck,
): Promise<WorkflowAgentVerdict> {
  const parts = agentRuntimeParts(options);

  if (check.kind === "model") {
    try {
      await parts.checkModel(check.modelId);
    } catch (error) {
      if (
        error instanceof DbException &&
        error.error.code === "AI_MODEL_NOT_ALLOWED"
      ) {
        return { kind: "model", allowed: false };
      }

      throw error;
    }

    return { kind: "model", allowed: true };
  }

  const { toolApproval } = parts;

  if (typeof toolApproval !== "function") {
    return {
      kind: "tool",
      status: toolApproval[check.toolCall.toolName] ?? "not-applicable",
    };
  }

  // SAFETY: the call crossed the step boundary as plain data, so it has the
  // fields of a tool call but not the type the tool set infers for it.
  const asked = {
    toolCall: { type: "tool-call", ...check.toolCall },
    tools: parts.tools,
    toolsContext: {},
    runtimeContext: parts.run,
    messages: [...check.messages],
  } as Parameters<AgentToolApprovalFunction>[0];

  return {
    kind: "tool",
    status: (await toolApproval(asked)) ?? "not-applicable",
  };
}

/**
 * A `WorkflowAgent` from an agent row, with the same tools, instructions,
 * runtime context and gateway attribution as `createAgentRuntime`. The model
 * check and the tool-call check run in the app's `check` step, once per model
 * and once per tool call: a call that asks waits for the user through the
 * agent's `toolApproval` setting, and `toolApprovalSecret` signs the requests.
 * A denied call becomes an `execution-denied` tool result that the model sees,
 * not a thrown error.
 */
export function createWorkflowAgentRuntime(
  options: WorkflowAgentRuntimeOptions,
): WorkflowAgent<ToolSet, AgentRunContext> {
  const { toolApprovalSecret, check, ...shared } = options;
  const { agent } = shared;
  const parts = agentRuntimeParts({ ...shared, authorizeModel: false });
  const model = options.model(agent.model);
  const models = new Map<string, Promise<boolean>>();

  const modelAllowed = (modelId: string): Promise<boolean> => {
    const known = models.get(modelId);

    if (known !== undefined) {
      return known;
    }

    const asked = check({ kind: "model", modelId }).then(
      (verdict) => verdict.kind === "model" && verdict.allowed,
    );

    models.set(modelId, asked);

    return asked;
  };

  return new WorkflowAgent<ToolSet, AgentRunContext>({
    id: agent.id,
    model,
    tools: parts.tools,
    toolApproval: async ({ toolCall, messages }) => {
      const verdict = await check({
        kind: "tool",
        toolCall: {
          toolCallId: toolCall.toolCallId,
          toolName: toolCall.toolName,
          input: toolCall.input,
        },
        messages,
      });

      return verdict.kind === "tool" ? verdict.status : CHECK_FAILED;
    },
    ...(parts.instructions === "" ? {} : { instructions: parts.instructions }),
    stopWhen: options.stopWhen ?? isStepCount(20),
    runtimeContext: parts.run,
    ...(toolApprovalSecret === undefined
      ? {}
      : { experimental_toolApprovalSecret: toolApprovalSecret }),
    prepareCall: (call) => {
      const providerOptions = parts.withGateway(call.providerOptions);

      return providerOptions === undefined ? {} : { providerOptions };
    },
    prepareStep: async (step) => {
      // A model factory is a step function the workflow can't read an id
      // from, and only the model built above can be one, so check that model.
      const modelId = modelIdOf(
        typeof step.model === "function" ? model : step.model,
      );

      if (!(await modelAllowed(modelId))) {
        throw modelNotAllowed(modelId);
      }

      return {};
    },
  });
}
