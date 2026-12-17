import type {
  OperationContext,
  OperationDefinition,
  OperationError,
} from "../operations/types.ts";

import { dbError } from "../core/errors.ts";
import { runOperation, toOperationError } from "../operations/operation.ts";

/** Result returned by an AI SDK tool projected from an operation. */
export type AiOperationToolResult<O = unknown> =
  | {
      readonly ok: true;
      readonly data: O;
      readonly hidden?: readonly string[];
      readonly replayed?: boolean;
    }
  | { readonly ok: false; readonly error: OperationError };

/**
 * One projected AI SDK tool descriptor (structurally compatible with AI SDK
 * `tool()`).
 */
export interface AiOperationTool {
  readonly description: string;
  readonly parameters?: Readonly<Record<string, unknown>>;
  execute(args: unknown): Promise<AiOperationToolResult>;
}

/** Byte-size report for a set of projected AI tools. */
export interface OperationToolsReport {
  readonly totalBytes: number;
  readonly perTool: Readonly<Record<string, number>>;
}

/**
 * Grouping option: combine operations into one tool with an action
 * discriminator.
 */
export interface OperationToolGroup {
  readonly name: string;
  readonly description?: string;
  readonly discriminator?: string;
}

/** Any operation definition accepted by `operationTools`. */
export type AnyOperationDefinition<DbT = unknown> = OperationDefinition<
  // oxlint-disable-next-line typescript/no-explicit-any -- OperationDefinition is invariant in I across input schema and handler (1 finding)
  any,
  // oxlint-disable-next-line typescript/no-explicit-any -- OperationDefinition is covariant in O across output schema and handler (1 finding)
  any,
  DbT
>;

/** Options for `operationTools`. */
export interface OperationToolsOptions<DbT = unknown> {
  readonly group?: OperationToolGroup;
  readonly describe?: (operation: AnyOperationDefinition<DbT>) => string;
  readonly context?: (
    operation: AnyOperationDefinition<DbT>,
    args: unknown,
  ) => OperationContext<DbT> | Promise<OperationContext<DbT>>;
}

/** Return value of `operationTools`. */
export interface OperationToolsProjection {
  readonly tools: Readonly<Record<string, AiOperationTool>>;
  readonly report: OperationToolsReport;
}

function defaultDescription<DbT>(
  operation: AnyOperationDefinition<DbT>,
): string {
  const parts: string[] = [operation.description];

  if (operation.meta?.risk !== undefined) {
    parts.push(`Risk: ${operation.meta.risk}.`);
  }

  if (operation.meta?.effects && operation.meta.effects.length > 0) {
    parts.push(`Effects: ${operation.meta.effects.join(", ")}.`);
  }

  if (operation.idempotent) {
    parts.push("Supports idempotencyKey.");
  }

  return parts.join(" ");
}

function extractKeyAndInput(args: unknown): {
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

function utf8Bytes(value: unknown): number {
  return new TextEncoder().encode(JSON.stringify(value)).byteLength;
}

/**
 * Projects `defineOperation` definitions onto AI SDK tools. Supports grouping
 * into one tool with an `action` discriminator, generated descriptions, typed
 * `OperationError` failures, and a byte-size report per projected tool.
 */
export function operationTools<DbT = unknown>(
  operations: readonly AnyOperationDefinition<DbT>[],
  options: OperationToolsOptions<DbT> = {},
): OperationToolsProjection {
  const describe = options.describe ?? defaultDescription;
  const tools: Record<string, AiOperationTool> = {};
  const perTool: Record<string, number> = {};

  const invoke = async (
    operation: AnyOperationDefinition<DbT>,
    rawArgs: unknown,
  ): Promise<AiOperationToolResult> => {
    const { idempotencyKey, input } = extractKeyAndInput(rawArgs);

    const ctx =
      options.context === undefined
        ? {}
        : await options.context(operation, input);

    const outcome = await runOperation(operation, input, {
      ...ctx,
      ...(ctx.idempotencyKey === undefined
        ? idempotencyKey === undefined
          ? {}
          : { idempotencyKey }
        : {}),
    });

    if (!outcome.ok) {
      return { ok: false, error: toOperationError(outcome.error) };
    }

    return {
      ok: true,
      data: outcome.data.data,
      ...(outcome.data.hidden === undefined
        ? {}
        : { hidden: outcome.data.hidden }),
      ...(outcome.data.replayed === undefined
        ? {}
        : { replayed: outcome.data.replayed }),
    };
  };

  if (options.group === undefined) {
    for (const operation of operations) {
      const description = describe(operation);

      const parameters: Readonly<Record<string, unknown>> = {
        type: "object",
        properties: {
          ...(operation.idempotent
            ? { idempotencyKey: { type: "string" } }
            : {}),
        },
      };

      tools[operation.name] = {
        description,
        parameters,
        execute: (args) => invoke(operation, args),
      };
      perTool[operation.name] = utf8Bytes({
        name: operation.name,
        description,
        parameters,
      });
    }
  } else {
    const discriminator = options.group.discriminator ?? "action";
    const byName = new Map(operations.map((op) => [op.name, op]));

    const description =
      options.group.description ??
      operations.map((op) => `${op.name}: ${describe(op)}`).join(" ");

    const parameters: Readonly<Record<string, unknown>> = {
      type: "object",
      required: [discriminator],
      properties: {
        [discriminator]: {
          type: "string",
          enum: operations.map((op) => op.name),
        },
        input: { type: "object" },
        idempotencyKey: { type: "string" },
      },
    };

    const grouped: AiOperationTool = {
      description,
      parameters,
      async execute(args: unknown): Promise<AiOperationToolResult> {
        if (args === null || typeof args !== "object" || Array.isArray(args)) {
          return {
            ok: false,
            error: toOperationError(
              dbError(
                "validation",
                `Expected an object with "${discriminator}"`,
                {
                  issues: [
                    { message: `Expected an object with "${discriminator}"` },
                  ],
                },
              ),
            ),
          };
        }

        // SAFETY: checked non-null, non-array object above.
        const record = args as Readonly<Record<string, unknown>>;
        const action = record[discriminator];

        if (typeof action !== "string") {
          return {
            ok: false,
            error: toOperationError(
              dbError("validation", `Missing "${discriminator}" string`, {
                issues: [
                  {
                    message: `Missing "${discriminator}" string`,
                    path: [discriminator],
                  },
                ],
              }),
            ),
          };
        }

        const operation = byName.get(action);

        if (operation === undefined) {
          return {
            ok: false,
            error: toOperationError(
              dbError("validation", `Unknown operation "${action}"`, {
                issues: [
                  {
                    message: `Unknown operation "${action}"`,
                    path: [discriminator],
                  },
                ],
              }),
            ),
          };
        }

        const payload =
          record["input"] === undefined
            ? record
            : record["idempotencyKey"] === undefined
              ? record["input"]
              : {
                  // SAFETY: checked non-null object above.
                  ...(typeof record["input"] === "object" &&
                  record["input"] !== null
                    ? (record["input"] as Readonly<Record<string, unknown>>)
                    : {}),
                  idempotencyKey: record["idempotencyKey"],
                };

        return invoke(operation, payload);
      },
    };

    tools[options.group.name] = grouped;
    perTool[options.group.name] = utf8Bytes({
      name: options.group.name,
      description,
      parameters,
    });
  }

  const totalBytes = Object.values(perTool).reduce((sum, n) => sum + n, 0);

  return { tools, report: { totalBytes, perTool } };
}
