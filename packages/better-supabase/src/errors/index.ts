import type { DbError, DbErrorKind } from "../core/errors.ts";
import type { ProblemFormat } from "../core/problem.ts";
import type {
  SerializedError,
  ErrorMetaValue,
} from "../core/serialized-error.ts";

import { DbException } from "../core/db-exception.ts";
import { jsonPointer } from "../core/json-pointer.ts";
import { toProblem } from "../core/problem.ts";
import { guidanceOf } from "./guidance.ts";

export type {
  SerializedError,
  ErrorMetaValue,
  ErrorNextStep,
  ErrorSeverity,
} from "../core/serialized-error.ts";

/** The dotted code of a `DbError`: `DB.CONFLICT` for the kind `conflict`. */
export type DbErrorCode = `DB.${Uppercase<DbErrorKind>}`;

/** The page with one section per `DbError` kind. */
export const DB_ERRORS_URL = "https://bettersupabase.com/docs/database-errors";

export interface SerializeErrorOptions {
  /**
   * Add `why`, `fix`, `next`, the SQLSTATE and the names of tables, columns and
   * constraints. Defaults to false, which is safe to send to a browser. Turn it
   * on for logs, developer tools and agents that work on the code.
   */
  readonly expose?: boolean;
}

type Meta = Record<string, ErrorMetaValue | undefined>;

const pointerOf = (path: readonly PropertyKey[] | undefined): string =>
  `#${encodeURI(jsonPointer(...(path ?? []).map((key) => (typeof key === "number" ? key : String(key)))))}`;

/** What Problem Details already tells a client, without its messages. */
function clientMeta(error: DbError): Meta {
  const problem = toProblem(error);

  return {
    kind: error.kind,
    status: error.status,
    reason: problem.code,
    required: problem.required,
    scopes: problem.scopes,
    permission: problem.permission,
    permissions: problem.permissions,
    approval:
      problem.approval === undefined ? undefined : { id: problem.approval.id },
    retryAfter: problem.retryAfter,
    meter: problem.meter,
    limit: problem.limit,
    maxAffected: problem.maxAffected,
    // The messages may quote the rejected value, so only the paths are kept.
    pointers: problem.issues?.map(({ path }) => pointerOf(path)),
    fields: problem.fields?.map(({ path, code }) => ({
      pointer: pointerOf(path),
      code,
    })),
  };
}

/** Database identifiers, which only `expose` adds. */
function serverMeta(error: DbError): Meta {
  const { sqlstate, constraint, columns, column } = toProblem(error, {
    expose: true,
  });

  return {
    sqlstate,
    table: error.table,
    constraint,
    columns,
    column,
    maxRows: error.kind === "truncated" ? error.maxRows : undefined,
    function: error.kind === "validation" ? error.function : undefined,
  };
}

function defined(meta: Meta): Readonly<Record<string, ErrorMetaValue>> {
  const out: Record<string, ErrorMetaValue> = {};

  for (const [key, value] of Object.entries(meta)) {
    if (value !== undefined) {
      out[key] = value;
    }
  }

  return out;
}

/** The dotted code of a kind. */
const codeOf = (kind: DbErrorKind): DbErrorCode =>
  // SAFETY: `toUpperCase()` on a DbErrorKind is what `Uppercase` computes.
  `DB.${kind.toUpperCase() as Uppercase<DbErrorKind>}`;

const docsUrlOf = (kind: DbErrorKind): string => `${DB_ERRORS_URL}#${kind}`;

/**
 * A `DbError` or `DbException` as a `SerializedError`, the shape the CLI's
 * errors have too. The default is safe to send to a browser; `expose: true`
 * adds the cause, the fix and the database identifiers for a log or a
 * developer.
 *
 * The raw database message, `details` and a prose `hint` are never copied,
 * because they can quote row values. `message` is the error's own only when the
 * app, a block or a `raise exception` wrote it for the caller.
 */
export function serializeError(
  error: DbError | DbException,
  options: SerializeErrorOptions = {},
): SerializedError<DbErrorCode> {
  const plain = error instanceof DbException ? error.error : error;
  const guidance = guidanceOf(plain);
  const problem = toProblem(plain);
  const expose = options.expose === true;

  return {
    code: codeOf(plain.kind),
    severity: guidance.severity,
    message:
      (expose ? guidance.message : undefined) ??
      problem.detail ??
      problem.title,
    ...(expose ? { why: guidance.why, fix: guidance.fix } : {}),
    next: expose ? guidance.next : [],
    docsUrl: docsUrlOf(plain.kind),
    retryable: guidance.retryable,
    userActionRequired: guidance.userActionRequired,
    meta: defined({
      ...clientMeta(plain),
      ...(expose ? { ...serverMeta(plain), ...defined(guidance.meta) } : {}),
    }),
  };
}

/**
 * A `format` for `problemResponse()` and the `problem` option of the blocks. It
 * keeps the Problem Details as they are and adds `retryable`,
 * `userActionRequired` and `docsUrl`; with `expose` also `why`, `fix` and
 * `next`.
 *
 * `expose` here covers the guidance only: advice about grants and policies
 * tells a stranger how the database is set up, so it stays off unless you set
 * it. The option of the same name on `problemResponse()` covers the raw
 * database fields.
 */
export function explainProblem(
  options: SerializeErrorOptions = {},
): ProblemFormat {
  return (problem, error) => {
    const { why, fix, next, docsUrl, retryable, userActionRequired } =
      serializeError(error, options);

    return {
      ...problem,
      docsUrl,
      retryable,
      userActionRequired,
      ...(options.expose === true ? { why, fix, next } : {}),
    };
  };
}
