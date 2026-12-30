import type { SystemModelMessage, ToolSet } from "ai";

import type { GatewayOptions, GatewayOptionsInput } from "./gateway-options.ts";
import type {
  InstructionsInput,
  PromptCache,
  ResolvedPromptCache,
} from "./prompt-cache.ts";

import { gatewayOptions } from "./gateway-options.ts";
import {
  markTools,
  resolvePromptCache,
  systemMessages,
} from "./prompt-cache.ts";

/** Reasoning effort levels supported by the AI SDK `reasoning` option. */
export type AgentReasoningEffort =
  | "none"
  | "minimal"
  | "low"
  | "medium"
  | "high"
  | "xhigh";

/**
 * Input for `agentTurnSettings`, which builds model-call settings without an
 * `agents` row.
 */
export interface AgentTurnSettingsInput<TOOLS extends ToolSet = ToolSet> {
  readonly tools?: TOOLS;
  /**
   * Stable core tools placed at the front of `toolOrder`. When cache markers
   * are active, the last present core tool carries the prompt cache marker so
   * optional tools added after it do not bust the core prefix.
   */
  readonly coreToolNames?: readonly string[];
  /**
   * Tool names in desired order after `coreToolNames`. When omitted and `tools`
   * is provided, remaining keys of `tools` follow in sorted order.
   */
  readonly toolNames?: readonly string[];
  /**
   * Static and dynamic system instructions. The first message is cache-marked
   * when enabled.
   */
  readonly instructions?: InstructionsInput;
  /** Gateway options built with `gatewayOptions` (without a refusing `policy`). */
  readonly gateway?: Omit<GatewayOptionsInput, "policy">;
  /**
   * Prompt cache settings. Markers on core tools and the first system message
   * default to on (`true`); set `false` or `{ markers: false }` to leave them
   * unmarked. When provided, also forwarded to `gatewayOptions` unless
   * `gateway.promptCache` overrides it.
   */
  readonly promptCache?: PromptCache;
  /** Reasoning effort passed to the AI SDK as `reasoning`. */
  readonly reasoningEffort?: AgentReasoningEffort;
  /** Additional provider options merged alongside `gateway`. */
  readonly providerOptions?: Readonly<Record<string, Record<string, unknown>>>;
}

/** Model-call settings returned by `agentTurnSettings`. */
export interface AgentTurnSettings<TOOLS extends ToolSet = ToolSet> {
  /**
   * Always `false` so mid-conversation system messages cannot break the cached
   * prefix.
   */
  readonly allowSystemInMessages: false;
  readonly instructions: readonly SystemModelMessage[];
  readonly providerOptions: {
    readonly gateway: GatewayOptions;
    readonly [provider: string]: Record<string, unknown>;
  };
  readonly reasoning?: AgentReasoningEffort;
  readonly toolOrder?: readonly string[];
  readonly tools?: TOOLS;
}

function compareText(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function orderedToolNames(
  coreToolNames: readonly string[] | undefined,
  toolNames: readonly string[] | undefined,
  tools: ToolSet | undefined,
): string[] | undefined {
  const seen = new Set<string>();
  const order: string[] = [];

  const add = (name: string): void => {
    if (!seen.has(name)) {
      seen.add(name);
      order.push(name);
    }
  };

  for (const name of coreToolNames ?? []) {
    add(name);
  }

  if (toolNames !== undefined) {
    for (const name of toolNames) {
      add(name);
    }
  } else if (tools !== undefined) {
    for (const name of Object.keys(tools).toSorted(compareText)) {
      add(name);
    }
  }

  return order.length === 0 ? undefined : order;
}

function markerCacheOf(
  promptCache: PromptCache | undefined,
  coreToolNames: readonly string[] | undefined,
  toolOrder: readonly string[] | undefined,
): ResolvedPromptCache | undefined {
  const markOrder =
    coreToolNames !== undefined && coreToolNames.length > 0
      ? coreToolNames
      : toolOrder;

  if (promptCache === false) {
    return undefined;
  }

  const base =
    promptCache === undefined || promptCache === true ? {} : promptCache;

  return resolvePromptCache({
    ...base,
    ...(markOrder === undefined ? {} : { toolOrder: markOrder }),
  });
}

/**
 * Builds deterministic, cache-friendly settings for one agent or `streamText`
 * turn without requiring an `agents` block database row.
 */
export function agentTurnSettings<TOOLS extends ToolSet = ToolSet>(
  input: AgentTurnSettingsInput<TOOLS> = {},
): AgentTurnSettings<TOOLS> {
  const toolOrder = orderedToolNames(
    input.coreToolNames,
    input.toolNames,
    input.tools,
  );

  const effectivePromptCache = input.gateway?.promptCache ?? input.promptCache;

  const markerCache = markerCacheOf(
    effectivePromptCache,
    input.coreToolNames,
    toolOrder,
  );

  const gatewayInput: Omit<GatewayOptionsInput, "policy"> = {
    ...(input.promptCache === undefined
      ? {}
      : { promptCache: input.promptCache }),
    ...input.gateway,
  };

  const { gateway } = gatewayOptions(gatewayInput);

  const instructions = systemMessages(input.instructions, markerCache);

  const tools =
    input.tools === undefined ? undefined : markTools(input.tools, markerCache);

  return {
    allowSystemInMessages: false,
    instructions,
    providerOptions: { ...input.providerOptions, gateway },
    ...(input.reasoningEffort === undefined
      ? {}
      : { reasoning: input.reasoningEffort }),
    ...(toolOrder === undefined ? {} : { toolOrder }),
    ...(tools === undefined ? {} : { tools }),
  };
}
