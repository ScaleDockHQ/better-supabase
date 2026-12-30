/**
 * A tool set as plain data, and back. A workflow can't hold a tool's Zod schema
 * or its description function across a step boundary, so a step serializes the
 * tools once (`toolManifest`) and the workflow rebuilds them from the JSON
 * Schema (`rebuildTools`) with a step function as `execute`.
 *
 * `rebuildTools` is safe inside a `"use workflow"` function: it needs the
 * manifest and `jsonSchema` from `ai`, nothing else.
 */
import type { JSONSchema7, Tool, ToolApprovalStatus, ToolSet } from "ai";

import { asSchema, jsonSchema } from "ai";

/** One tool as JSON. */
export interface ToolManifestEntry {
  readonly name: string;
  /** The description the model reads, with a description function resolved. */
  readonly description?: string;
  readonly inputSchema: JSONSchema7;
  readonly outputSchema?: JSONSchema7;
  readonly strict?: boolean;
  /** Whether a durable executor may run the tool again after a crash. */
  readonly replay?: "never" | "safe";
  /** The tool's `metadata`, which reaches its tool calls and not the model. */
  readonly metadata?: NonNullable<Tool["metadata"]>;
  /** The tool's fixed approval status, from the `toolApproval` option. */
  readonly approval?: ToolApprovalStatus;
  /** The tool's `providerOptions`, such as a prompt cache marker. */
  readonly providerOptions?: Tool["providerOptions"];
}

/** The tools in the order they are sent to the model. */
export type ToolManifest = readonly ToolManifestEntry[];

export interface ToolManifestOptions {
  /**
   * The tools every call shares, in the order they are sent. Tools that are not
   * listed follow by name, so the order is the same on every run.
   */
  readonly toolOrder?: readonly string[];
  /**
   * The context per tool name, as the agent's `toolsContext`, for description
   * functions.
   */
  readonly toolsContext?: Readonly<Record<string, unknown>>;
  /**
   * The approval status per tool name, such as `user-approval` for a tool a
   * person has to confirm. `rebuildTools` returns it as the agent's
   * `toolApproval` setting. A status that depends on the call stays a function
   * in the workflow.
   */
  readonly toolApproval?: Readonly<Record<string, ToolApprovalStatus>>;
}

function ordered(
  names: readonly string[],
  toolOrder: readonly string[],
): string[] {
  const pinned = toolOrder.filter((name) => names.includes(name));

  const rest = names
    .filter((name) => !pinned.includes(name))
    .toSorted((a, b) => (a < b ? -1 : a > b ? 1 : 0));

  return [...pinned, ...rest];
}

/**
 * Serializes the tools that run in the app (function tools) to plain data: the
 * resolved description, the JSON Schema of the input and output, and the tool's
 * metadata. Provider-executed tools have no schema of their own and are left
 * out; add them again in the workflow. Approval is not part of a tool: the
 * agent's `toolApproval` decides it.
 */
export async function toolManifest(
  tools: ToolSet,
  options: ToolManifestOptions = {},
): Promise<ToolManifestEntry[]> {
  const names = ordered(Object.keys(tools), options.toolOrder ?? []);
  const manifest: ToolManifestEntry[] = [];

  for (const name of names) {
    const tool = tools[name];

    if (tool === undefined || tool.type === "provider") {
      continue;
    }

    const description =
      typeof tool.description === "function"
        ? tool.description({ context: options.toolsContext?.[name] })
        : tool.description;

    const approval = options.toolApproval?.[name];

    manifest.push({
      name,
      ...(description === undefined ? {} : { description }),
      inputSchema: await asSchema(tool.inputSchema).jsonSchema,
      ...(tool.outputSchema === undefined
        ? {}
        : { outputSchema: await asSchema(tool.outputSchema).jsonSchema }),
      ...(tool.strict === undefined ? {} : { strict: tool.strict }),
      ...(tool.replay === undefined ? {} : { replay: tool.replay }),
      ...(tool.metadata === undefined ? {} : { metadata: tool.metadata }),
      ...(approval === undefined ? {} : { approval }),
      ...(tool.providerOptions === undefined
        ? {}
        : { providerOptions: tool.providerOptions }),
    });
  }

  return manifest;
}

export interface RebuildToolsOptions {
  /**
   * The function that runs a tool: usually one `"use step"` function for every
   * tool, which reads the tool's name from its context and validates the input
   * against the tool's own schema.
   */
  readonly execute: (entry: ToolManifestEntry) => Tool["execute"];
  /**
   * More fields per tool that can't be serialized: `contextSchema`,
   * `toModelOutput` or a `needsApproval` function.
   */
  readonly extend?: (
    entry: ToolManifestEntry,
  ) => Pick<Tool, "contextSchema" | "toModelOutput">;
}

export interface RebuiltTools {
  readonly tools: ToolSet;
  /** The manifest's order, for the agent's `toolOrder`. */
  readonly toolOrder: string[];
  /** The tools with a fixed approval status, for the agent's `toolApproval`. */
  readonly toolApproval: Record<string, ToolApprovalStatus>;
}

/**
 * Builds the tool set back from a manifest, with its order and the approval
 * status per tool, to pass to the agent as `tools`, `toolOrder` and
 * `toolApproval`. The model's input is checked against the JSON Schema only, so
 * the `execute` step validates it against the tool's own schema before it
 * runs.
 */
export function rebuildTools(
  manifest: ToolManifest,
  options: RebuildToolsOptions,
): RebuiltTools {
  const tools: ToolSet = {};
  const toolApproval: Record<string, ToolApprovalStatus> = {};

  for (const entry of manifest) {
    const execute = options.execute(entry);

    if (entry.approval !== undefined) {
      toolApproval[entry.name] = entry.approval;
    }

    tools[entry.name] = {
      ...(entry.description === undefined
        ? {}
        : { description: entry.description }),
      inputSchema: jsonSchema(entry.inputSchema),
      ...(entry.outputSchema === undefined
        ? {}
        : { outputSchema: jsonSchema(entry.outputSchema) }),
      ...(entry.strict === undefined ? {} : { strict: entry.strict }),
      ...(entry.replay === undefined ? {} : { replay: entry.replay }),
      ...(entry.metadata === undefined ? {} : { metadata: entry.metadata }),
      ...(entry.providerOptions === undefined
        ? {}
        : { providerOptions: entry.providerOptions }),
      ...(execute === undefined ? {} : { execute }),
      ...options.extend?.(entry),
    };
  }

  return {
    tools,
    toolOrder: manifest.map((entry) => entry.name),
    toolApproval,
  };
}
