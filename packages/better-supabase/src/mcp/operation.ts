import type { ProblemOptions } from "../core/problem.ts";
import type {
  OperationContext,
  OperationDefinition,
} from "../operations/types.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { ToolContext, ToolDefinition } from "./mcp-types.ts";
import type { ToolResult } from "./protocol.ts";

import { runOperation } from "../operations/operation.ts";
import { problemResult, textResult } from "./protocol.ts";

/** Options for projecting an operation onto an MCP `ToolDefinition`. */
export interface OperationToolOptions<
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
  DbT = unknown,
> {
  readonly name?: string;
  readonly problem?: ProblemOptions;
  readonly context?: (
    ctx: ToolContext<M, F, E, C, P, B>,
  ) => Partial<OperationContext<DbT>> | Promise<Partial<OperationContext<DbT>>>;
}

function splitIdempotencyKey(args: unknown): {
  readonly idempotencyKey: string | undefined;
  readonly input: unknown;
} {
  if (args === null || typeof args !== "object" || Array.isArray(args)) {
    return { idempotencyKey: undefined, input: args };
  }

  // SAFETY: checked non-null, non-array object above.
  const record = args as Readonly<Record<string, unknown>>;
  const key = record["idempotencyKey"];

  if (typeof key !== "string" || key.trim() === "") {
    return { idempotencyKey: undefined, input: args };
  }

  const { idempotencyKey: _ignored, ...rest } = record;

  return { idempotencyKey: key.trim(), input: rest };
}

/**
 * Projects a `defineOperation` definition onto an MCP `ToolDefinition`. Uses
 * `operation.<name>` as the authorization operation key, extracts an optional
 * `idempotencyKey` argument into the shared `begin_idempotent` scope, and maps
 * errors with `problemResult`.
 */
export function operationTool<
  I,
  O,
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
  DbT = unknown,
>(
  operation: OperationDefinition<I, O, DbT>,
  options: OperationToolOptions<M, F, E, C, P, B, DbT> = {},
): ToolDefinition<M, F, E, unknown, C, P, string, B> {
  return {
    name: options.name ?? operation.name,
    title: operation.title,
    description: operation.description,
    operation: operation.operationKey,
    permission: operation.permission ?? null,
    ...(operation.enforcement === undefined
      ? {}
      : { enforcement: operation.enforcement }),
    ...(operation.meta === undefined ? {} : { meta: operation.meta }),
    async run(args, ctx): Promise<ToolResult> {
      const extra =
        options.context === undefined ? {} : await options.context(ctx);

      const { idempotencyKey, input } = splitIdempotencyKey(args);

      // SAFETY: MCP ToolContext db matches the operation's DbT when not overridden.
      const fallbackDb = ctx.db as DbT;

      const outcome = await runOperation(operation, input, {
        ...(extra.db === undefined ? { db: fallbackDb } : {}),
        ...extra,
        ...(extra.idempotencyKey === undefined
          ? idempotencyKey === undefined
            ? {}
            : { idempotencyKey }
          : {}),
      });

      if (!outcome.ok) {
        return problemResult(outcome.error, options.problem);
      }

      const payload =
        outcome.data.hidden === undefined
          ? outcome.data.data
          : { data: outcome.data.data, hidden: outcome.data.hidden };

      return textResult(payload);
    },
  };
}
