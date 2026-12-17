import type { ProblemResponseOptions } from "../core/problem.ts";
import type {
  OperationContext,
  OperationDefinition,
} from "../operations/types.ts";

import { dbError } from "../core/errors.ts";
import { problemResponse } from "../core/problem.ts";
import {
  extractIdempotencyKey,
  runOperation,
} from "../operations/operation.ts";

/** Route context passed by Next.js App Router handlers. */
export interface OperationRouteParams {
  readonly params?:
    | Readonly<Record<string, string>>
    | Promise<Readonly<Record<string, string>>>;
}

/** Options for `operationRoute`. */
export interface OperationRouteOptions<DbT = unknown> {
  readonly status?: number;
  readonly problem?: ProblemResponseOptions;
  readonly context?: (
    request: Request,
    params: Readonly<Record<string, string>>,
  ) => OperationContext<DbT> | Promise<OperationContext<DbT>>;
}

/** A Next.js App Router handler built from a `defineOperation` definition. */
export type OperationRouteHandler = (
  request: Request,
  routeContext?: OperationRouteParams,
) => Promise<Response>;

async function readRequestInput(
  request: Request,
  params: Readonly<Record<string, string>>,
): Promise<
  | { readonly ok: true; readonly value: unknown }
  | { readonly ok: false; readonly response: Response }
> {
  if (request.method === "GET" || request.method === "HEAD") {
    const url = new URL(request.url);
    const query: Record<string, string> = { ...params };

    for (const [key, value] of url.searchParams.entries()) {
      query[key] = value;
    }

    return { ok: true, value: query };
  }

  const text = await request.text();

  if (text.trim() === "") {
    return { ok: true, value: Object.keys(params).length > 0 ? params : {} };
  }

  try {
    const parsed: unknown = JSON.parse(text);

    if (
      parsed !== null &&
      typeof parsed === "object" &&
      !Array.isArray(parsed) &&
      Object.keys(params).length > 0
    ) {
      return { ok: true, value: { ...params, ...parsed } };
    }

    return { ok: true, value: parsed };
  } catch {
    return {
      ok: false,
      response: problemResponse(
        dbError("validation", "Request body must be valid JSON", {
          issues: [{ message: "Request body must be valid JSON" }],
        }),
      ),
    };
  }
}

/**
 * Projects a `defineOperation` definition onto a Next.js App Router handler.
 * Extracts `Idempotency-Key` from the request, runs through `runOperation`,
 * and maps errors to RFC 9457 `problemResponse`.
 */
export function operationRoute<I, O, DbT = unknown>(
  operation: OperationDefinition<I, O, DbT>,
  options: OperationRouteOptions<DbT> = {},
): OperationRouteHandler {
  return async (
    request: Request,
    routeContext?: OperationRouteParams,
  ): Promise<Response> => {
    const params =
      routeContext?.params === undefined ? {} : await routeContext.params;
    const input = await readRequestInput(request, params);

    if (!input.ok) {
      return input.response;
    }

    const ctx =
      options.context === undefined
        ? {}
        : await options.context(request, params);
    const idempotencyKey =
      ctx.idempotencyKey ?? extractIdempotencyKey(request);

    const outcome = await runOperation(operation, input.value, {
      ...ctx,
      ...(idempotencyKey === undefined ? {} : { idempotencyKey }),
    });

    if (!outcome.ok) {
      return problemResponse(outcome.error, options.problem);
    }

    const status = options.status ?? operation.status ?? 200;

    if (status === 204) {
      return new Response(null, { status: 204 });
    }

    const body =
      outcome.data.hidden === undefined
        ? outcome.data.data
        : {
            data: outcome.data.data,
            hidden: outcome.data.hidden,
          };

    return Response.json(body, {
      status,
      ...(outcome.data.replayed
        ? { headers: { "idempotency-replayed": "true" } }
        : {}),
    });
  };
}
