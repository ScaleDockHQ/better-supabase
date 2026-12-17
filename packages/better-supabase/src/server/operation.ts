import type { OperationContext, OperationDefinition } from "../operations/types.ts";
import type { ActionMethod } from "../spec/resource.ts";
import type { ResourceAction, ResourceContext } from "./resource-types.ts";

import { extractIdempotencyKey, runOperation } from "../operations/operation.ts";
import { defineAction } from "./resource-execute.ts";

/** Options for projecting an operation onto a REST resource action and OpenAPI entry. */
export interface OperationActionOptions<DbT = unknown> {
  readonly method?: ActionMethod;
  readonly path?: string;
  readonly status?: number;
  readonly context?: (
    ctx: ResourceContext<DbT>,
  ) =>
    | Partial<OperationContext<DbT>>
    | Promise<Partial<OperationContext<DbT>>>;
}

/**
 * Projects a `defineOperation` definition onto a `ResourceAction` (which
 * carries the `ResourceActionSpec` for OpenAPI). Reads `Idempotency-Key` from
 * the HTTP request and routes it through `runOperation`.
 */
export function operationAction<I, O, DbT = unknown>(
  operation: OperationDefinition<I, O, DbT>,
  options: OperationActionOptions<DbT> = {},
): ResourceAction<string, DbT> {
  const method = options.method ?? operation.method ?? "POST";
  const path =
    options.path ??
    operation.path ??
    `/${operation.name.replaceAll(".", "/")}`;

  return defineAction<DbT, string, typeof operation.input>({
    method,
    path,
    summary: operation.title,
    description: operation.description,
    ...(operation.input === undefined ? {} : { input: operation.input }),
    ...(operation.output === undefined ? {} : { output: operation.output }),
    ...(options.status === undefined
      ? operation.status === undefined
        ? {}
        : { status: operation.status }
      : { status: options.status }),
    ...(operation.permission === undefined
      ? {}
      : { permission: operation.permission }),
    ...(operation.enforcement === undefined
      ? {}
      : { enforcement: operation.enforcement }),
    ...(operation.emits === undefined ? {} : { emits: operation.emits }),
    async handler(ctx, args) {
      const extra =
        options.context === undefined ? {} : await options.context(ctx);
      const idempotencyKey =
        extra.idempotencyKey ?? extractIdempotencyKey(ctx.request);
      const rawInput =
        args.data ?? (args.id === undefined ? args.query : { id: args.id });
      const tenantId = ctx.context["tenantId"];
      const userId = ctx.context["userId"];

      const outcome = await runOperation(operation, rawInput, {
        db: ctx.db,
        request: ctx.context,
        ...(typeof tenantId === "string" ? { organizationId: tenantId } : {}),
        ...(typeof userId === "string" ? { callerId: userId } : {}),
        ...extra,
        ...(idempotencyKey === undefined ? {} : { idempotencyKey }),
      });

      if (!outcome.ok) {
        return outcome;
      }

      return outcome.data.hidden === undefined
        ? outcome.data.data
        : {
            data: outcome.data.data,
            hidden: outcome.data.hidden,
          };
    },
  });
}
