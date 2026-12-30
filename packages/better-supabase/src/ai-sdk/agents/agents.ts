import type {
  JSONValue,
  LanguageModel,
  StopCondition,
  SystemModelMessage,
  ToolLoopAgentSettings,
  ToolSet,
} from "ai";

import { isStepCount, ToolLoopAgent } from "ai";

import type { SessionActor } from "../../auth/actor.ts";
import type { Agent } from "../../blocks/agents/agents.ts";
import type { AiChat, AiToolPolicy } from "../../blocks/ai-chat/ai-chat.ts";
import type {
  Knowledge,
  KnowledgeHit,
  KnowledgeSearchOptions,
} from "../../blocks/knowledge/knowledge.ts";
import type { AnyAuthorizer } from "../../core/authorizer.ts";
import type { DecisionSink, ToolTracer } from "../../core/decision.ts";
import type { OperationTable } from "../../core/operations.ts";
import type { RequestContext } from "../../core/plugin.ts";
import type {
  ResultsFilter,
  SearchToolOptions,
} from "../embeddings/embeddings.ts";
import type { GatewayOptions } from "../gateway-options.ts";
import type { InstructionsInput, PromptCache } from "../prompt-cache.ts";
import type { AgentToolApprovalFunction } from "./approval.ts";
import type {
  AgentCaller,
  AgentModelAuthorizer,
  AgentResultsContext,
  AgentRunContext,
  AgentToolAuthorizer,
  AgentToolOperation,
  AgentToolOperations,
  AgentToolPermissions,
  AgentUntrustedCheck,
} from "./authorization.ts";
import type { AgentCompactOptions } from "./compaction.ts";

import { toolDelegated } from "../../auth/actor.ts";
import { effectsNeedApproval } from "../../config/authorization.ts";
import { searchTool } from "../embeddings/embeddings.ts";
import { gatewayOptions } from "../gateway-options.ts";
import {
  markTools,
  resolvePromptCache,
  systemMessages,
} from "../prompt-cache.ts";
import { agentToolApproval, composedApproval } from "./approval.ts";
import {
  agentRunContext,
  agentToolOperation,
  assertModelAllowed,
  modelIdOf,
} from "./authorization.ts";
import { createCompactor } from "./compaction.ts";

/**
 * The tools an agent may call: the ones it lists (none when it lists none),
 * without the tenant's `deny` tools and, when the session's `actor` is an
 * agent, without the ones it wasn't delegated.
 */
export function agentTools(
  agent: Pick<Agent, "tools">,
  available: ToolSet,
  policies: Readonly<Record<string, AiToolPolicy>> = {},
  actor?: SessionActor,
): ToolSet {
  const allowed = new Set(agent.tools);
  const tools: ToolSet = {};

  for (const [name, tool] of Object.entries(available)) {
    if (!allowed.has(name)) {
      continue;
    }

    if (!toolDelegated(actor, name)) {
      continue;
    }

    const policy = policies[name];

    if (policy === "deny") {
      continue;
    }

    tools[name] = tool;
  }

  return tools;
}

/** The knowledge scopes an agent searches; `agent` without an id is its own. */
export function agentScopes(
  agent: Pick<Agent, "id" | "knowledgeScopes">,
): NonNullable<KnowledgeSearchOptions["scopes"]> {
  return agent.knowledgeScopes.map((scope) =>
    scope.scope === "agent" && scope.id === undefined
      ? { scope: "agent", id: agent.id }
      : scope,
  );
}

export interface AgentRuntimeOptions {
  readonly agent: Agent;
  /** The model for the agent's `model` id; the app picks one when it is unset. */
  readonly model: (modelId: string | undefined) => LanguageModel;
  /** Every tool the app offers; the agent gets the ones it may call. */
  readonly tools?: ToolSet;
  /** `approvals.policies(organizationId)` of the ai-chat block. */
  readonly policies?: Readonly<Record<string, AiToolPolicy>>;
  /**
   * Adds a `search_knowledge` tool over the agent's knowledge scopes.
   * `options.audience` names who the agent's answers are for.
   */
  readonly knowledge?: {
    readonly knowledge: Knowledge;
    readonly organizationId: string;
    readonly options: SearchToolOptions;
  };
  /**
   * What comes before the agent's own instructions, such as the app's rules: a
   * text or system messages. The runtime sends the instructions as system
   * messages, the app's first and the agent's after them, so the part that is
   * the same for every agent can be cached.
   */
  readonly instructions?: InstructionsInput;
  /**
   * Prompt caching: the gateway's `caching` and a `sessionId` from
   * `gateway.chatId`, the pinned `toolOrder`, and cache markers on the last
   * tool of that order and on the first system message.
   */
  readonly promptCache?: PromptCache;
  /** Default 20 steps. */
  readonly stopWhen?: StopCondition<ToolSet> | StopCondition<ToolSet>[];
  /**
   * The app's approval check for each tool call. It runs after the permission
   * check and before the tenant's `policies`, and the stricter answer wins:
   * `denied` over `user-approval` over `approved`. A throw denies.
   */
  readonly toolApproval?: AgentToolApprovalFunction;
  /**
   * The user the agent runs for, from the verified session. It is the principal
   * of every check and the AI Gateway's `user`; the agent is only the actor.
   * For a run nobody invoked, pass the publishing user.
   */
  readonly caller?: AgentCaller;
  /**
   * The session's actor, from `actorOf(claims)`. When it is an agent, the run
   * gets only the tools its `act.tools` lists, and a call to any other is
   * denied (`AGENT_TOOL_NOT_DELEGATED`). A read-only agent makes the run's
   * `act` read-only.
   */
  readonly actor?: SessionActor;
  /**
   * Lets the run write as the user: its `act` gets `read_only: false`. Off by
   * default, so `actor_may_write()` refuses the run's database writes unless
   * the app opts in. A read-only session `actor` keeps the run read-only.
   */
  readonly write?: boolean;
  /**
   * Called before every model call with the model id and the run context.
   * `false` or a throw refuses the run with a `forbidden` error before the
   * model is called. Defaults to the tenant's model catalog
   * (`catalogModelAuthorizer(chats)`), so `chats` is required without it; pass
   * `false` to allow every model.
   */
  readonly authorizeModel?: AgentModelAuthorizer | false;
  /**
   * The ai-chat client whose model catalog (`models.allowed`) decides which
   * models a run may use when `authorizeModel` is unset.
   */
  readonly chats?: Pick<AiChat, "models">;
  /**
   * Receives a decision event for every tool call (principal, actor,
   * permission, outcome, reason). It only observes; a throw is dropped.
   */
  readonly onDecision?: DecisionSink;
  /**
   * Wraps every tool call, such as `traceToolCalls()` from
   * `better-supabase/otel` for an `execute_tool <name>` span.
   */
  readonly traceTool?: ToolTracer;
  /**
   * Drops the knowledge hits the caller may not read, before the reranker,
   * `onHits` and the model see them.
   */
  readonly results?: ResultsFilter<KnowledgeHit, AgentResultsContext>;
  /**
   * The provider's operations (`authorization.operations`). An `ai.tool.<name>`
   * entry sets the tool's permission over `permissions`, and a `high` risk
   * makes the tool wait for the user's approval.
   */
  readonly operations?: OperationTable;
  /** Each tool's own permission; `false` marks a tool that needs none. */
  readonly permissions?: AgentToolPermissions;
  /** The provider operation each tool checks, in place of `ai.tool.<name>`. */
  readonly toolOperations?: AgentToolOperations;
  /**
   * Checks the caller's permission for each tool call. With it, a tool without
   * a permission (from `operations` or `permissions`) is denied, and so is a
   * check that returns `false` or throws.
   */
  readonly authorizeTool?: AgentToolAuthorizer;
  /**
   * The server's `Authorizer`, checked on each tool call with the tool's
   * declared permission (`operations` or `permissions`). `approval-required`
   * waits for the user's approval (`user-approval`), and any other non-grant
   * denies.
   */
  readonly authorizer?: AnyAuthorizer;
  /**
   * The verified request context (`ctx.db.$context`) passed to `authorizer`
   * along with its runtime (`memo` and `sessionKey`).
   */
  readonly context?: RequestContext;
  /**
   * Answers whether the run has read content from outside the app (such as an
   * email or a web page). Sets `AuthorizationContext.untrusted` on `authorizer`
   * checks so an authorizer may require approval after untrusted content. A
   * throw counts as untrusted.
   */
  readonly untrusted?: AgentUntrustedCheck;
  /**
   * AI Gateway attribution for every model call: the caller's id as `user`, and
   * the tenant, `feature` (default `agent`), `agent:<id>` and `tags` as tags.
   * `options` adds gateway options; a `user` in it is dropped.
   */
  readonly gateway?: {
    readonly feature?: string;
    readonly chatId?: string;
    readonly tags?: readonly string[];
    readonly options?: GatewayOptions;
  };
  /**
   * Telemetry for the agent's calls. The runtime sets `functionId`
   * (`agent:<id>`) and exposes the run's `organizationId` to the integrations,
   * so `meterTelemetry` can meter the tenant; what you pass wins.
   */
  readonly telemetry?: RuntimeSettings["telemetry"];
  /**
   * Signs tool approval requests (AI SDK 7 `experimental_toolApprovalSecret`),
   * so a client can't forge an approval.
   */
  readonly toolApprovalSecret?: string | Uint8Array;
  /** Other `ToolLoopAgent` settings, such as `toolCallConcurrency` or `output`. */
  readonly settings?: AgentPassthroughOptions;
  /**
   * Your `prepareCall`. It runs first; the library then merges its context and
   * the gateway attribution into what it returns.
   */
  readonly prepareCall?: RuntimeSettings["prepareCall"];
  /**
   * Your `prepareStep`. It runs after the library's model check; its result is
   * used, and its `messages` are pruned when `compact` is set.
   */
  readonly prepareStep?: RuntimeSettings["prepareStep"];
  /**
   * Prunes old reasoning and tool calls once a step's input reaches
   * `afterInputTokens`, and with `summarize` replaces the older messages with a
   * summary. Between two thresholds the messages stay as they are, so the
   * prompt cache keeps matching.
   */
  readonly compact?: AgentCompactOptions;
}

type RuntimeSettings = ToolLoopAgentSettings<never, ToolSet>;

/**
 * `ToolLoopAgent` settings the runtime passes through. The library owns the
 * ones that carry its checks (`tools`, `toolApproval`, `runtimeContext`,
 * `instructions`, `stopWhen`, `id` and `model`).
 */
export type AgentPassthroughOptions = Omit<
  RuntimeSettings,
  | "id"
  | "model"
  | "tools"
  | "toolApproval"
  | "instructions"
  | "stopWhen"
  | "runtimeContext"
  | "prepareCall"
  | "prepareStep"
  | "telemetry"
  | "experimental_telemetry"
  | "experimental_toolApprovalSecret"
>;

type ProviderOptionsMap = NonNullable<
  ToolLoopAgentSettings<never, ToolSet>["providerOptions"]
>;

const stringTags = (value: JSONValue | undefined): string[] =>
  Array.isArray(value)
    ? value.filter((tag): tag is string => typeof tag === "string")
    : [];

/**
 * The library's `providerOptions.gateway` merged into the call's own: the
 * library's `user` always wins, `tags` are the union (library first), and every
 * other key, nested under `gateway` or under another provider, keeps the call's
 * value over the library's.
 */
export function mergeGatewayOptions(
  call: ProviderOptionsMap | undefined,
  library: { readonly gateway: GatewayOptions } | undefined,
): ProviderOptionsMap | undefined {
  if (library === undefined) {
    return call;
  }

  const own: Record<string, JSONValue | undefined> = call?.["gateway"] ?? {};
  const base: Record<string, JSONValue | undefined> = { ...library.gateway };

  for (const [key, value] of Object.entries(own)) {
    if (key === "tags" || (key === "user" && base["user"] !== undefined)) {
      continue;
    }

    base[key] = value;
  }

  const tags = [
    ...new Set([
      ...stringTags(library.gateway.tags),
      ...stringTags(own["tags"]),
    ]),
  ];

  if (tags.length > 0) {
    base["tags"] = tags;
  }

  return { ...call, gateway: base };
}

/** What `createAgentRuntime` and the workflow runtime share. */
export interface AgentRuntimeParts {
  readonly tools: ToolSet;
  /**
   * The tools the tenant's policy or the provider's risk makes wait for the
   * user.
   */
  readonly ask: Readonly<Record<string, "user-approval">>;
  /** The app's instructions and the agent's own, as system messages. */
  readonly instructions: SystemModelMessage[];
  /** The pinned tool order of the prompt cache, when one is set. */
  readonly toolOrder: readonly string[] | undefined;
  readonly run: AgentRunContext;
  readonly operation: (name: string) => AgentToolOperation;
  /** The tool-call check as `ToolLoopAgent`'s `toolApproval`. */
  readonly toolApproval:
    | AgentToolApprovalFunction
    | Record<string, "user-approval">;
  /** The call's `providerOptions` with the gateway attribution merged in. */
  readonly withGateway: (
    providerOptions: ProviderOptionsMap | undefined,
  ) => ProviderOptionsMap | undefined;
  /** Refuses the run when the app's model check says so. */
  readonly checkModel: (model: LanguageModel) => Promise<void>;
}

/**
 * The default model check: the tenant's model catalog (`models.allowed` of the
 * ai-chat block), as the chat route uses it. A model the catalog lists is
 * allowed, and an empty catalog allows every model. Without `chats` it throws:
 * pass `chats`, your own `authorizeModel`, or `authorizeModel: false`.
 */
export function catalogModelAuthorizer(
  chats: Pick<AiChat, "models"> | undefined,
): AgentModelAuthorizer {
  if (chats === undefined) {
    throw new TypeError(
      "createAgentRuntime: pass chats for the model catalog check, your own authorizeModel, or authorizeModel: false to allow every model",
    );
  }

  return async (modelId, run) => {
    const allowed = await chats.models.allowed(run.organizationId ?? null);

    if (!allowed.ok) {
      return false;
    }

    return (
      allowed.data.length === 0 ||
      allowed.data.some((model) => model.id === modelId)
    );
  };
}

/** Wraps each tool's `execute` in `trace`, keeping the tool otherwise. */
function traced(tools: ToolSet, trace: ToolTracer): void {
  for (const [name, tool] of Object.entries(tools)) {
    const { execute } = tool;

    if (execute === undefined) {
      continue;
    }

    tools[name] = {
      ...tool,
      execute: (input, call) =>
        trace({ name, callId: call.toolCallId }, () => {
          const output: unknown = execute(input, call);

          return Promise.resolve(output);
        }),
    };
  }
}

/** The tools, approvals, context and attribution of an agent row. */
export function agentRuntimeParts(
  options: Omit<AgentRuntimeOptions, "model">,
): AgentRuntimeParts {
  const { agent } = options;

  const tools = agentTools(
    agent,
    options.tools ?? {},
    options.policies,
    options.actor,
  );

  const searchesKnowledge =
    options.knowledge !== undefined &&
    agent.knowledgeScopes.length > 0 &&
    toolDelegated(options.actor, "search_knowledge");

  const run = agentRunContext(
    agent,
    options.caller,
    [...Object.keys(tools), ...(searchesKnowledge ? ["search_knowledge"] : [])],
    options.actor,
    options.write === true,
  );

  if (searchesKnowledge) {
    const { knowledge, organizationId, options: search } = options.knowledge;

    const filter = options.results;
    tools["search_knowledge"] = searchTool(knowledge, organizationId, {
      ...search,
      scopes: agentScopes(agent),
      ...(filter === undefined
        ? {}
        : {
            results: (hits, { query }) =>
              filter(hits, { ...run, toolName: "search_knowledge", query }),
          }),
    });
  }

  const operation = (name: string): AgentToolOperation =>
    agentToolOperation(
      name,
      options.operations,
      options.permissions,
      options.toolOperations,
    );

  const ask: Record<string, "user-approval"> = {
    ...agentToolApproval(tools, options.policies),
  };

  for (const name of Object.keys(tools)) {
    const { risk, effects } = operation(name);

    if (risk === "high" || effectsNeedApproval(effects)) {
      ask[name] = "user-approval";
    }
  }

  if (options.traceTool !== undefined) {
    traced(tools, options.traceTool);
  }

  const authorizeModel =
    options.authorizeModel === false
      ? undefined
      : (options.authorizeModel ?? catalogModelAuthorizer(options.chats));

  const cache = resolvePromptCache(options.promptCache, {
    chatId: options.gateway?.chatId,
  });

  const instructions = [
    ...systemMessages(options.instructions, cache),
    ...systemMessages(agent.instructions),
  ];

  const gateway =
    options.gateway === undefined &&
    options.caller === undefined &&
    cache === undefined
      ? undefined
      : gatewayOptions({
          context: {
            ...(run.userId === undefined ? {} : { userId: run.userId }),
            ...(run.organizationId === undefined
              ? {}
              : { organizationId: run.organizationId }),
            ...(options.gateway?.chatId === undefined
              ? {}
              : { chatId: options.gateway.chatId }),
            feature: options.gateway?.feature ?? "agent",
            tags: [`agent:${agent.id}`, ...(options.gateway?.tags ?? [])],
          },
          ...(options.gateway?.options === undefined
            ? {}
            : { options: options.gateway.options }),
          ...(options.promptCache === undefined
            ? {}
            : { promptCache: options.promptCache }),
        });

  const checkedModels = new Map<string, Promise<void>>();

  return {
    tools: cache === undefined ? tools : markTools(tools, cache),
    ask,
    instructions,
    toolOrder: cache?.toolOrder,
    run,
    operation,
    toolApproval:
      Object.keys(tools).length === 0 &&
      options.toolApproval === undefined &&
      options.authorizeTool === undefined &&
      options.authorizer === undefined &&
      options.actor === undefined &&
      options.onDecision === undefined
        ? ask
        : composedApproval({
            actor: options.actor,
            approve: options.toolApproval,
            ask,
            authorizeTool: options.authorizeTool,
            authorizer: options.authorizer,
            context: options.context,
            untrusted: options.untrusted,
            operation,
            run,
            onDecision: options.onDecision,
          }),
    withGateway: (providerOptions) =>
      mergeGatewayOptions(providerOptions, gateway),
    checkModel: async (model) => {
      if (authorizeModel === undefined) {
        return;
      }

      const modelId = modelIdOf(model);
      const cached = checkedModels.get(modelId);

      if (cached !== undefined) {
        return cached;
      }

      const check = assertModelAllowed(authorizeModel, model, run).catch(
        (error: unknown) => {
          checkedModels.delete(modelId);

          throw error;
        },
      );

      checkedModels.set(modelId, check);

      return check;
    },
  };
}

/** A `ToolLoopAgent` from an agent row. */
export function createAgentRuntime(
  options: AgentRuntimeOptions,
): ToolLoopAgent<never, ToolSet> {
  const { agent } = options;
  const parts = agentRuntimeParts(options);
  const { run } = parts;

  const { prepareCall, prepareStep } = options;

  const compact =
    options.compact === undefined
      ? undefined
      : createCompactor(options.compact);

  return new ToolLoopAgent({
    ...options.settings,
    id: agent.id,
    model: options.model(agent.model),
    tools: parts.tools,
    toolApproval: parts.toolApproval,
    ...(parts.instructions.length === 0
      ? {}
      : { instructions: parts.instructions }),
    ...(parts.toolOrder === undefined ? {} : { toolOrder: parts.toolOrder }),
    stopWhen: options.stopWhen ?? isStepCount(20),
    runtimeContext: run,
    telemetry: {
      functionId: `agent:${agent.id}`,
      includeRuntimeContext: { organizationId: true },
      ...options.telemetry,
    },
    ...(options.toolApprovalSecret === undefined
      ? {}
      : { experimental_toolApprovalSecret: options.toolApprovalSecret }),
    prepareCall: async (call) => {
      const own = prepareCall === undefined ? call : await prepareCall(call);
      const providerOptions = parts.withGateway(own.providerOptions);

      return {
        ...own,
        runtimeContext: { ...own.runtimeContext, ...run },
        ...(providerOptions === undefined ? {} : { providerOptions }),
      };
    },
    prepareStep: async (step) => {
      await parts.checkModel(step.model);

      const own = prepareStep === undefined ? {} : await prepareStep(step);

      if (own?.model !== undefined) {
        await parts.checkModel(own.model);
      }

      if (compact === undefined) {
        return own;
      }

      return {
        ...own,
        messages: await compact({
          steps: step.steps,
          messages: own?.messages ?? step.messages,
        }),
      };
    },
  });
}
