import type { StandardSchemaV1 } from "@standard-schema/spec";

import type {
  AuthorizationOperation,
  RowFields,
} from "../config/authorization.ts";
import type { Action, ActionCall } from "../core/automation.ts";
import type { DbError, ValidationIssue } from "../core/errors.ts";
import type { Result } from "../core/result.ts";
import type {
  OperationContext,
  OperationDefinition,
  OperationError,
  OperationListing,
  OperationResult,
  OperationSpec,
} from "./types.ts";

import { checkPermission } from "../core/authorizer.ts";
import { defineAction as defineAutomationAction } from "../core/automation.ts";
import { dbError, isDbError, statusOf } from "../core/errors.ts";
import { idempotentCall } from "../core/idempotent-write.ts";
import { OPERATION_PREFIXES, operationPermission } from "../core/operations.ts";
import { toProblem } from "../core/problem.ts";
import { AsyncResult, err, ok, toDbError } from "../core/result.ts";

const OPERATION_NAME = /^[a-z][a-z0-9_.-]*$/u;

/** Defines one operation that projects to REST, OpenAPI, MCP, AI SDK, automation and CLI. */
export function defineOperation<
  I = unknown,
  O = unknown,
  DbT = unknown,
>(
  spec: OperationSpec<I, O, DbT>,
): OperationDefinition<I, O, DbT> {
  if (!OPERATION_NAME.test(spec.name)) {
    throw new TypeError(
      `Invalid operation name "${spec.name}": use lowercase letters, digits, ".", "_" and "-"`,
    );
  }

  return Object.freeze({
    ...spec,
    apiVersion: 1,
    operationKey: `${OPERATION_PREFIXES.operation}${spec.name}`,
  });
}

/** Derives the `AuthorizationOperation` entry for an operation definition. */
export function operationAuthorization<I, O, DbT>(
  operation: OperationDefinition<I, O, DbT>,
): AuthorizationOperation | undefined {
  if (operation.permission === undefined) {
    return undefined;
  }

  return {
    permission: operation.permission,
    meta: {
      ...operation.meta,
      title: operation.meta?.title ?? operation.title,
    },
    ...(operation.approval === undefined
      ? {}
      : { approval: operation.approval }),
  };
}

/** Converts a `DbError` into the typed `OperationError` shape for AI tools and workflow steps. */
export function toOperationError(error: DbError): OperationError {
  const problem = toProblem(error);

  return {
    code: problem.code ?? error.hint ?? error.kind.toUpperCase(),
    status: problem.status ?? statusOf(error.kind),
    detail: problem.detail ?? error.message,
    kind: error.kind,
  };
}

/** Reads the `Idempotency-Key` header from a `Headers` or `Request`. */
export function extractIdempotencyKey(
  source: Headers | Request | undefined,
): string | undefined {
  if (source === undefined) {
    return undefined;
  }

  const headers = source instanceof Headers ? source : source.headers;
  const value = headers.get("idempotency-key")?.trim();

  return value === undefined || value === "" ? undefined : value;
}

function maskObject(
  value: Readonly<Record<string, unknown>>,
  rowFields: RowFields,
  hidden: Set<string>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  for (const [key, entry] of Object.entries(value)) {
    const decision = rowFields[key];

    if (decision !== undefined && !decision.read) {
      hidden.add(key);
      continue;
    }

    out[key] = entry;
  }

  return out;
}

/** Masks unreadable fields according to `RowFields` and returns their names in `hidden`. */
export function maskOperationResult<O>(
  data: O,
  rowFields: RowFields | undefined,
): { readonly data: O; readonly hidden: readonly string[] } {
  if (rowFields === undefined || data === null || typeof data !== "object") {
    return { data, hidden: [] };
  }

  const hidden = new Set<string>();

  if (Array.isArray(data)) {
    const masked = data.map((item) =>
      item !== null && typeof item === "object" && !Array.isArray(item)
        ? maskObject(
            // SAFETY: checked non-null, non-array object above.
            item as Readonly<Record<string, unknown>>,
            rowFields,
            hidden,
          )
        : item,
    );

    return {
      // SAFETY: masking removes unreadable keys while preserving the array shape.
      data: masked as O,
      hidden: [...hidden].toSorted(),
    };
  }

  const masked = maskObject(
    // SAFETY: checked non-null, non-array object above.
    data as Readonly<Record<string, unknown>>,
    rowFields,
    hidden,
  );

  return {
    // SAFETY: masking removes unreadable keys while preserving the object shape.
    data: masked as O,
    hidden: [...hidden].toSorted(),
  };
}

async function validateSchema<T>(
  schema: StandardSchemaV1<unknown, T>,
  value: unknown,
  label: string,
): Promise<Result<T>> {
  const result = await schema["~standard"].validate(value);

  if (result.issues === undefined) {
    return ok(result.value);
  }

  const issues: ValidationIssue[] = result.issues.map((issue) => ({
    message: issue.message,
    ...(issue.path === undefined
      ? {}
      : {
          path: issue.path.map((segment) =>
            typeof segment === "object" && segment !== null && "key" in segment
              ? (segment.key as PropertyKey)
              : (segment as PropertyKey),
          ),
        }),
  }));

  return err(
    dbError("validation", `${label} failed validation`, {
      issues,
    }),
  );
}

/**
 * Runs an operation with schema validation, one authorization check under
 * `operation.<name>`, shared idempotency through `idempotentCall`, and
 * hidden-field marking from `rowFields`. Never throws for database errors.
 */
export async function runOperation<I, O, DbT>(
  operation: OperationDefinition<I, O, DbT>,
  rawInput: unknown,
  ctx: OperationContext<DbT> = {},
): Promise<Result<OperationResult<O>>> {
  let input: I;

  if (operation.input === undefined) {
    // SAFETY: without an input schema, callers pass I directly.
    input = rawInput as I;
  } else {
    const parsed = await validateSchema(
      operation.input,
      rawInput,
      `${operation.name} input`,
    );

    if (!parsed.ok) {
      return parsed;
    }

    input = parsed.data;
  }

  if (ctx.authorizer !== undefined) {
    const permission = operationPermission(
      ctx.operations,
      operation.operationKey,
      operation.permission,
    );

    if (permission !== undefined) {
      const subjectId = operation.subject?.id?.(input);
      const decision = await checkPermission({
        authorizer: ctx.authorizer,
        permission,
        resource: {
          type: operation.subject?.type ?? operation.name,
          ...(subjectId === undefined ? {} : { id: subjectId }),
        },
        context: ctx.request,
        intent: operation.method === "GET" ? "read" : "write",
        ...(operation.enforcement === undefined
          ? {}
          : { enforcement: operation.enforcement }),
        ...(ctx.actor === undefined ? {} : { actor: ctx.actor }),
      });

      if (!decision.ok) {
        return decision;
      }
    }
  }

  const execute = async (): Promise<Result<O>> => {
    try {
      const outcome = await operation.handler(input, ctx);

      if (!outcome.ok) {
        return outcome;
      }

      if (operation.output === undefined) {
        return outcome;
      }

      return validateSchema(
        operation.output,
        outcome.data,
        `${operation.name} output`,
      );
    } catch (cause) {
      return err(isDbError(cause) ? cause : toDbError(cause));
    }
  };

  let replayed = false;
  let result: Result<O>;

  if (
    operation.idempotent === true &&
    ctx.idempotencyKey !== undefined &&
    ctx.claims !== undefined
  ) {
    let executed = false;
    const outcome = await idempotentCall<O>({
      claims: ctx.claims,
      key: ctx.idempotencyKey,
      scope: ctx.scope ?? ctx.callerId ?? ctx.organizationId ?? "anonymous",
      name: operation.operationKey,
      args: input,
      run: () =>
        new AsyncResult(
          (async () => {
            executed = true;

            return execute();
          })(),
        ),
      // SAFETY: stored body was serialized from O by idempotentCall on the first run.
      decode: (stored) => stored as O,
    });

    if (!outcome.ok) {
      return outcome;
    }

    replayed = !executed;
    result = ok(outcome.data);
  } else {
    result = await execute();
  }

  if (!result.ok) {
    return result;
  }

  const masked = maskOperationResult(result.data, ctx.rowFields);

  return ok({
    data: masked.data,
    ...(masked.hidden.length === 0 ? {} : { hidden: masked.hidden }),
    ...(replayed ? { replayed: true } : {}),
  });
}

/** Options for projecting an operation to an automation `Action`. */
export interface OperationActionSpecOptions<DbT = unknown> {
  readonly context?: (
    call: ActionCall,
  ) => OperationContext<DbT> | Promise<OperationContext<DbT>>;
}

/** Projects an operation to an automation `Action` (`apiVersion: 1`), forwarding `call.key` as `idempotencyKey`. */
export function operationActionSpec<I, O, DbT>(
  operation: OperationDefinition<I, O, DbT>,
  options: OperationActionSpecOptions<DbT> = {},
): Action {
  return defineAutomationAction({
    kind: operation.name,
    title: operation.title,
    description: operation.description,
    ...(operation.input === undefined ? {} : { config: operation.input }),
    run: async (call) => {
      const base =
        options.context === undefined ? {} : await options.context(call);
      const outcome = await runOperation(
        operation,
        call.action.config ?? call.context.payload ?? {},
        {
          ...base,
          organizationId: base.organizationId ?? call.context.organizationId,
          idempotencyKey: base.idempotencyKey ?? call.key,
        },
      );

      if (!outcome.ok) {
        return outcome;
      }

      return ok(outcome.data);
    },
  });
}

/** Returns the serializable listing entry for one operation. */
export function describeOperation<I, O, DbT>(
  operation: OperationDefinition<I, O, DbT>,
): OperationListing {
  return {
    name: operation.name,
    operationKey: operation.operationKey,
    title: operation.title,
    description: operation.description,
    permission: operation.permission,
    risk: operation.meta?.risk,
    effects: operation.meta?.effects,
    idempotent: operation.idempotent === true,
    expectedVersion: operation.expectedVersion === true,
    emits: operation.emits ?? [],
    errors: operation.errors ?? [],
    authorization: operationAuthorization(operation),
  };
}
