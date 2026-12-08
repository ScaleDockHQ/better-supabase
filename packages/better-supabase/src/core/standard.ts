import type { StandardSchemaV1 } from "@standard-schema/spec";

import type { DbErrorKinds, ValidationIssue } from "./errors.ts";
import type { Result } from "./result.ts";

import { dbError } from "./errors.ts";
import { err, ok } from "./result.ts";

export type { StandardSchemaV1 };

/**
 * Validates with any Standard Schema (zod, valibot, arktype, ...). `marker`
 * adds `source` and `function` to the `validation` error.
 */
export async function validate<S extends StandardSchemaV1>(
  schema: S,
  value: unknown,
  label = "value",
  marker?: Pick<DbErrorKinds["validation"], "source" | "function">,
): Promise<Result<StandardSchemaV1.InferOutput<S>>> {
  // Awaiting a synchronous result only costs a tick, and keeps the bundle
  // small.
  const outcome = await schema["~standard"].validate(value);

  if (outcome.issues) {
    return err(
      dbError("validation", `Invalid ${label}`, {
        ...marker,
        issues: toIssues(outcome.issues),
      }),
    );
  }

  // SAFETY: a result without issues carries the schema's output type, which the
  // spec types as unknown here.
  return ok(outcome.value as StandardSchemaV1.InferOutput<S>);
}

/** Standard Schema issues as JSON-safe `ValidationIssue`s. */
export function toIssues(
  issues: readonly StandardSchemaV1.Issue[],
): readonly ValidationIssue[] {
  return issues.map((issue) => {
    const path = issue.path?.map((segment) => {
      const key = typeof segment === "object" ? segment.key : segment;

      // DbError stays JSON-serializable, and JSON drops symbols.
      return typeof key === "symbol" ? String(key) : key;
    });

    return path && path.length > 0
      ? { message: issue.message, path }
      : { message: issue.message };
  });
}
