import type { NextRequest } from "next/server.js";

import type { DbError, ValidationIssue } from "../core/errors.ts";
import type { StandardSchemaV1 } from "../core/standard.ts";

import { dbError, dbErrorOf } from "../core/errors.ts";
import { err, ok, toDbError } from "../core/result.ts";
import { toIssues } from "../core/standard.ts";
import { formDataObject } from "../server/kit.ts";
import { isResult } from "../server/respond.ts";

/** The Standard Schema validators of a typed route's input. */
export interface RouteInputSchemas {
  /** The dynamic segments, such as `{ organizationId }`. */
  readonly params?: StandardSchemaV1;
  /**
   * The search params as an object: a key sent once is a string, a repeated key
   * an array of strings. Coerce numbers and booleans in the schema.
   */
  readonly query?: StandardSchemaV1;
  /**
   * The body: JSON, or `FormData` as an object (repeated keys become arrays).
   * Never read for `GET` and `HEAD`.
   */
  readonly body?: StandardSchemaV1;
}

/** Maps a handler's error to the response, or `undefined` for the default. */
export type RouteProblemMapper = (
  error: unknown,
) => DbError | Response | undefined;

type SectionValues = {
  readonly params: unknown;
  readonly query: unknown;
  readonly body: unknown;
};

const READS_ONLY: ReadonlySet<string> = new Set(["GET", "HEAD"]);

/** The search params as an object; a repeated key becomes an array. */
export function queryObject(
  search: URLSearchParams,
): Record<string, string | string[]> {
  const out: Record<string, string | string[]> = {};

  for (const key of new Set(search.keys())) {
    const values = search.getAll(key);
    out[key] = values.length > 1 ? values : (values[0] ?? "");
  }

  return out;
}

function invalidBody(message: string): DbError {
  return dbError("validation", "Invalid body", {
    issues: [{ message, path: ["body"] }],
  });
}

/** The raw body: JSON, form fields as an object, or text. */
async function readBody(
  request: Request,
): Promise<
  | { readonly ok: true; readonly data: unknown }
  | { readonly ok: false; readonly error: DbError }
> {
  if (READS_ONLY.has(request.method.toUpperCase())) {
    return { ok: true, data: undefined };
  }

  const type = request.headers.get("content-type")?.toLowerCase() ?? "";

  if (
    type.startsWith("multipart/form-data") ||
    type.startsWith("application/x-www-form-urlencoded")
  ) {
    try {
      return { ok: true, data: formDataObject(await request.formData()) };
    } catch {
      return { ok: false, error: invalidBody("The form data is not valid") };
    }
  }

  const text = await request.text();

  if (text === "") {
    return { ok: true, data: undefined };
  }

  if (type === "" || type.includes("json")) {
    try {
      const parsed: unknown = JSON.parse(text);

      return { ok: true, data: parsed };
    } catch {
      return { ok: false, error: invalidBody("The body is not valid JSON") };
    }
  }

  return { ok: true, data: text };
}

/**
 * Validates each section that has a schema; a section without one passes as it
 * came. Every failing section reports its issues in one `validation` error, the
 * path of each issue starting with the section's name.
 */
export async function readRouteInput(
  request: Request,
  params: unknown,
  schemas: RouteInputSchemas | undefined,
): Promise<
  | { readonly ok: true; readonly data: SectionValues }
  | { readonly ok: false; readonly error: DbError }
> {
  let body: unknown;

  if (schemas?.body) {
    const read = await readBody(request);

    if (!read.ok) {
      return read;
    }

    body = read.data;
  }

  const raw: SectionValues = {
    params,
    query: queryObject(new URL(request.url).searchParams),
    body,
  };

  const sections = ["params", "query", "body"] as const;
  const issues: ValidationIssue[] = [];
  const out: Record<string, unknown> = { ...raw };

  const outcomes = await Promise.all(
    sections.map(async (section) => {
      const schema = schemas?.[section];

      return schema
        ? ([section, await schema["~standard"].validate(raw[section])] as const)
        : undefined;
    }),
  );

  for (const outcome of outcomes) {
    if (!outcome) {
      continue;
    }

    const [section, result] = outcome;

    if (result.issues) {
      for (const issue of toIssues(result.issues)) {
        issues.push({
          message: issue.message,
          path: [section, ...(issue.path ?? [])],
        });
      }
    } else {
      out[section] = result.value;
    }
  }

  if (issues.length > 0) {
    return {
      ok: false,
      error: dbError("validation", "Invalid request", { issues }),
    };
  }

  // SAFETY: `out` holds the three sections, validated where a schema is set.
  return { ok: true, data: out as SectionValues };
}

/** The error of a failed bsb or better-result `Result`, else `undefined`. */
function failureOf(value: unknown): { readonly error: unknown } | undefined {
  if (isResult(value)) {
    return value.ok ? undefined : { error: value.error };
  }

  if (
    typeof value === "object" &&
    value !== null &&
    "status" in value &&
    value.status === "error" &&
    "error" in value &&
    "isErr" in value &&
    typeof value.isErr === "function"
  ) {
    return { error: value.error };
  }

  return undefined;
}

/** The value of a successful better-result `Result`, else the value itself. */
function unwrapOk(value: unknown): unknown {
  if (
    typeof value === "object" &&
    value !== null &&
    !isResult(value) &&
    "status" in value &&
    value.status === "ok" &&
    "value" in value &&
    "isOk" in value &&
    typeof value.isOk === "function"
  ) {
    return value.value;
  }

  return value;
}

/**
 * The response value of a failure: what `problem` mapped it to, else the
 * `DbError` it carries, else `toDbError`.
 */
export function problemOf(
  error: unknown,
  problem: RouteProblemMapper | undefined,
): Response | ReturnType<typeof err<DbError>> {
  const mapped = problem?.(error);

  if (mapped instanceof Response) {
    return mapped;
  }

  return err(mapped ?? dbErrorOf(error) ?? toDbError(error));
}

/**
 * A typed route handler's value, ready for `respond()`: a failed `Result` (bsb
 * or better-result) goes through `problem`, a better-result `Ok` unwraps,
 * anything else passes as it is.
 */
export function routeValue(
  value: unknown,
  problem: RouteProblemMapper | undefined,
): unknown {
  if (value instanceof Response) {
    return value;
  }

  const failure = failureOf(value);

  if (failure) {
    return problemOf(failure.error, problem);
  }

  const data = unwrapOk(value);

  return isResult(data) ? data : ok(data);
}

/** A route handler with the handler-first signature of `bsb.route`. */
type PlainRoute = (
  handler: (request: NextRequest, ctx: never) => unknown,
  options?: never,
) => (
  request: NextRequest,
  segment: { readonly params: Promise<unknown> },
) => Promise<Response>;

/** What the options-first form of `bsb.route` reads of its options. */
interface TypedRouteParts {
  readonly input?: RouteInputSchemas;
  readonly services?: (ctx: never) => unknown;
  readonly problem?: RouteProblemMapper;
}

/**
 * The options-first form on top of the handler-first one: reads and validates
 * the input, builds the services, runs the handler and maps its errors.
 */
function typedRoute(
  plain: PlainRoute,
  rethrow: (cause: unknown) => void,
  options: TypedRouteParts,
  handler: (input: never, ctx: never) => unknown,
): ReturnType<PlainRoute> {
  const { input, services, problem, ...guardOptions } = options;

  const run = async (
    request: NextRequest,
    ctx: { readonly params: unknown },
  ): Promise<unknown> => {
    const read = await readRouteInput(request, ctx.params, input);

    if (!read.ok) {
      return err(read.error);
    }

    try {
      // SAFETY: `ctx` is the route's context, which `services` and the handler
      // are typed to take; the input holds the validated sections.
      const value: unknown = await handler(
        { ...read.data, services: services?.(ctx as never), request } as never,
        ctx as never,
      );

      return routeValue(value, problem);
    } catch (cause) {
      rethrow(cause);

      const mapped = problem && !dbErrorOf(cause) ? problem(cause) : undefined;

      if (mapped === undefined) {
        throw cause;
      }

      return mapped instanceof Response ? mapped : err(mapped);
    }
  };

  // SAFETY: the guard options are the route options without the typed parts.
  return plain(run, guardOptions as never);
}

/**
 * `bsb.route` with both forms, told apart by the first argument: a handler
 * first, or the typed options first.
 */
export function routeOverloads(
  plain: PlainRoute,
  rethrow: (cause: unknown) => void,
): (first: unknown, second?: unknown) => ReturnType<PlainRoute> {
  // SAFETY: a function first is the handler-first form (a handler and its
  // options); anything else is the options-first form (options, a handler).
  return (first, second) =>
    typeof first === "function"
      ? plain(first as never, second as never)
      : typedRoute(plain, rethrow, first as TypedRouteParts, second as never);
}
