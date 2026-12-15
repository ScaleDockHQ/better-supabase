import type {
  CallToolResult,
  McpServer,
  RegisteredTool,
  ServerContext,
  StandardSchemaWithJSON,
} from "@modelcontextprotocol/server";

import type { ExplainPermissionToolOptions } from "../explain-permission-call.ts";

import { jsonReplacer } from "../../core/json.ts";
import { toProblem } from "../../core/problem.ts";
import { settle } from "../../server/respond.ts";
import {
  EXPLAIN_PERMISSION_TOOL,
  explainPermissionCall,
} from "../explain-permission-call.ts";
import { isObject } from "../json-rpc.ts";
import { MCP_AUTH_STATE_KEY } from "./sdk.ts";

/** The arguments of the `explain_permission` tool. */
export interface ExplainPermissionInput {
  /** The permission key, such as `tasks.write`. */
  readonly key: string;
  /** The member to explain. Defaults to the caller. */
  readonly userId?: string;
}

/**
 * The tool's input schema as the MCP SDK takes it: a Standard Schema that
 * validates `{ key, userId? }` and gives its JSON Schema to `tools/list`.
 */
export const explainPermissionInputSchema: StandardSchemaWithJSON<ExplainPermissionInput> =
  {
    "~standard": {
      version: 1,
      vendor: "better-supabase",
      validate(value: unknown) {
        const entries = new Map<string, unknown>(
          typeof value === "object" && value !== null && !Array.isArray(value)
            ? Object.entries(value)
            : [],
        );

        const key = entries.get("key");
        const userId = entries.get("userId");

        const extra = [...entries.keys()].filter(
          (name) => name !== "key" && name !== "userId",
        );

        if (typeof key !== "string" || key === "") {
          return {
            issues: [
              { message: "key must be a permission key", path: ["key"] },
            ],
          };
        }

        if (userId !== undefined && typeof userId !== "string") {
          return {
            issues: [{ message: "userId must be a string", path: ["userId"] }],
          };
        }

        if (extra.length > 0) {
          return {
            issues: extra.map((name) => ({
              message: `${name} is not an argument of explain_permission`,
              path: [name],
            })),
          };
        }

        return { value: userId === undefined ? { key } : { key, userId } };
      },
      jsonSchema: {
        input: () => structuredClone(EXPLAIN_PERMISSION_TOOL.inputSchema),
        output: () => structuredClone(EXPLAIN_PERMISSION_TOOL.inputSchema),
      },
    },
  };

/** Options of `registerExplainPermission` and `explainPermissionHandler`. */
export type ExplainPermissionRegistration = ExplainPermissionToolOptions & {
  /**
   * The user a call without `userId` explains. Defaults to the user
   * `createMcpAuth(...).serve` verified (`AuthInfo.extra.betterSupabase`).
   */
  readonly caller?: (ctx: ServerContext) => string | undefined;
  /** Puts the error's detail in a failed call's Problem Details. Default false. */
  readonly exposeErrors?: boolean;
  /**
   * The tool's permission on a server from `withBetterSupabaseMcp` or an
   * authorization library's wrapper; a plain `McpServer` ignores it. Defaults
   * to `null`: the permissions block's SQL, or `explain`, decides who may ask.
   */
  readonly permission?: unknown;
};

/** The user `createMcpAuth(...).serve` verified for this call, if any. */
function verifiedUser(ctx: ServerContext): string | undefined {
  const extra = ctx.http?.authInfo?.extra;
  const state: unknown = extra?.[MCP_AUTH_STATE_KEY];

  if (typeof state !== "object" || state === null) {
    return undefined;
  }

  const fields = new Map<string, unknown>(Object.entries(state));
  const user = fields.get("user");

  if (
    fields.get("kind") !== "user" ||
    typeof user !== "object" ||
    user === null
  ) {
    return undefined;
  }

  const id: unknown = new Map<string, unknown>(Object.entries(user)).get("id");

  return typeof id === "string" ? id : undefined;
}

/**
 * The `explain_permission` tool callback for an MCP SDK `McpServer`: it answers
 * from `explain` or the permissions client, as JSON text with
 * `structuredContent`, and a failed `Result` or a `DbError` as a tool error
 * with Problem Details.
 */
export function explainPermissionHandler(
  options: ExplainPermissionRegistration,
): (
  args: ExplainPermissionInput,
  ctx: ServerContext,
) => Promise<CallToolResult> {
  return async (args, ctx) => {
    const caller = options.caller?.(ctx) ?? verifiedUser(ctx);

    const outcome = await settle(() =>
      explainPermissionCall(options, args, caller),
    );

    return outcome.ok
      ? callResult(outcome.data, false)
      : callResult(
          toProblem(outcome.error, { expose: options.exposeErrors === true }),
          true,
        );
  };
}

/**
 * `value` as the SDK's `CallToolResult`: JSON text, and the object as
 * `structuredContent`.
 */
function callResult(value: unknown, isError: boolean): CallToolResult {
  // The same shape as `textResult` from the built-in server, written here so
  // this entry does not load that server's dispatcher.
  const structured = isObject(value) ? value : undefined;

  return {
    content: [
      {
        type: "text",
        text:
          typeof value === "string"
            ? value
            : JSON.stringify(value ?? null, jsonReplacer),
      },
    ],
    ...(structured === undefined ? {} : { structuredContent: structured }),
    ...(isError ? { isError: true } : {}),
  };
}

/**
 * Registers the read-only `explain_permission` tool on an MCP SDK `McpServer`
 * (`@modelcontextprotocol/server`), the same tool `explainPermissionTool` gives
 * `createMcp`. Wrap the server in your own authorization first: an `explain`
 * function decides who may ask about whom.
 */
export function registerExplainPermission(
  server: Pick<McpServer, "registerTool">,
  options: ExplainPermissionRegistration,
): RegisteredTool {
  const config = {
    title: EXPLAIN_PERMISSION_TOOL.title,
    description: EXPLAIN_PERMISSION_TOOL.description,
    inputSchema: explainPermissionInputSchema,
    annotations: { ...EXPLAIN_PERMISSION_TOOL.annotations },
    permission: options.permission ?? null,
  };

  return server.registerTool(
    options.name ?? EXPLAIN_PERMISSION_TOOL.name,
    config,
    explainPermissionHandler(options),
  );
}
