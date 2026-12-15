import type {
  DbError,
  DbErrorKind,
  DbErrorKinds,
  InputField,
  ValidationIssue,
} from "./errors.ts";

import { dbError, dbErrorOfStatus, statusOf } from "./errors.ts";
import { jsonPointer } from "./json-pointer.ts";
import {
  isRateLimitPolicyName,
  rateLimitHeader,
  rateLimitPolicyHeader,
} from "./ratelimit-headers.ts";
import { isStaleWrite } from "./stale-write.ts";

/** One finding of a validation problem. */
export interface ProblemError {
  readonly detail: string;
  /** Missing when the finding is about the whole input. */
  readonly pointer?: string;
}

/** RFC 9457 Problem Details, with the `DbError` fields as extension members. */
export interface ProblemDetails {
  readonly type: string;
  readonly title: string;
  readonly status: number;
  /**
   * What went wrong, for a person. The error's own message for a block or app
   * error with a stable code, a fixed sentence per kind for a database error,
   * and the raw message only with `expose`.
   */
  readonly detail?: string;
  readonly instance?: string;
  /** The `DbError` kind. */
  readonly kind: DbErrorKind;
  /**
   * The stable error code in upper snake case (`WEBHOOK_ENDPOINT_DISABLED`),
   * the one a client branches on. Never a SQLSTATE.
   */
  readonly code?: string;
  /** The SQLSTATE or PostgREST code (`23505`, `PGRST116`). Only with `expose`. */
  readonly sqlstate?: string;
  /** The Postgres `HINT` when it is prose, not a code. Only with `expose`. */
  readonly hint?: string;
  /** The constraint that failed. Only with `expose`. */
  readonly constraint?: string;
  /** The key columns of a failed constraint. Only with `expose`. */
  readonly columns?: readonly string[];
  /** The column of a `not_null` or `invalid_value` error. Only with `expose`. */
  readonly column?: string;
  /** What a `validation` answer rejected, as Standard Schema reports it. */
  readonly issues?: readonly ValidationIssue[];
  /**
   * The same findings in the shape of RFC 9457 section 3: a `detail` and the
   * JSON Pointer of the value at fault, as a URI fragment (`#/lines/0/price`).
   */
  readonly errors?: readonly ProblemError[];
  /** The inputs an `invalid_input` answer rejected, each with a path and a code. */
  readonly fields?: readonly InputField[];
  /** The assurance level a `forbidden` answer needs (`aal2`). */
  readonly required?: "aal1" | "aal2";
  /** The OAuth scopes a `forbidden` answer needs. */
  readonly scopes?: readonly string[];
  /** The permission key an authorizer denied. */
  readonly permission?: string;
  /** The permission keys a `forbidden` caller lacks. */
  readonly permissions?: readonly string[];
  /** The pending approval of an `APPROVAL_REQUIRED` answer. */
  readonly approval?: { readonly id: string };
  /** Seconds until a `rate_limited` or `quota_exceeded` caller may retry. */
  readonly retryAfter?: number;
  /**
   * The quota policies a throttled request exceeded, as
   * draft-ietf-httpapi-ratelimit-headers defines the member.
   */
  readonly "violated-policies"?: readonly string[];
  /** The meter a `quota_exceeded` answer ran out of, and its limit. */
  readonly meter?: string;
  readonly limit?: number;
  /** The row limit a `max_affected` write exceeded. */
  readonly maxAffected?: number;
}

/** The `type` prefix of problems that mean more than their HTTP status. */
export const PROBLEM_TYPE_BASE = "https://bettersupabase.com/problems/";
export const PROBLEM_CONTENT_TYPE = "application/problem+json";

/**
 * The problem type of a throttled request (draft-ietf-httpapi-ratelimit-headers
 * section 5.1), which `rate_limited` and `quota_exceeded` answers use.
 */
export const QUOTA_EXCEEDED_TYPE =
  "https://iana.org/assignments/http-problem-types#quota-exceeded";

/** RFC 9457 section 4.2.1: a problem that means only its HTTP status. */
const PROBLEM_TYPE_BLANK = "about:blank";

/** A stable error code: upper snake case with at least one underscore. */
const STABLE_CODE = /^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+$/;

/** A SQLSTATE (`23505`, `P0001`, `BS429`) or a PostgREST code (`PGRST116`). */
const SQLSTATE = /^(?:[0-9A-Z]{5}|PGRST\d+)$/;

/** RFC 9110 section 15 reason phrases, for `about:blank` titles. */
const STATUS_PHRASES: Readonly<Record<number, string>> = {
  400: "Bad Request",
  401: "Unauthorized",
  402: "Payment Required",
  403: "Forbidden",
  404: "Not Found",
  405: "Method Not Allowed",
  406: "Not Acceptable",
  408: "Request Timeout",
  409: "Conflict",
  410: "Gone",
  411: "Length Required",
  412: "Precondition Failed",
  413: "Content Too Large",
  414: "URI Too Long",
  415: "Unsupported Media Type",
  416: "Range Not Satisfiable",
  417: "Expectation Failed",
  421: "Misdirected Request",
  422: "Unprocessable Content",
  423: "Locked",
  424: "Failed Dependency",
  425: "Too Early",
  426: "Upgrade Required",
  428: "Precondition Required",
  429: "Too Many Requests",
  431: "Request Header Fields Too Large",
  451: "Unavailable For Legal Reasons",
  500: "Internal Server Error",
  501: "Not Implemented",
  502: "Bad Gateway",
  503: "Service Unavailable",
  504: "Gateway Timeout",
};

/** The RFC 9110 reason phrase of `status`, or `undefined` for an unknown one. */
function statusPhrase(status: number): string | undefined {
  return STATUS_PHRASES[status];
}

/**
 * Kinds that say nothing beyond their HTTP status. At their default status they
 * use `about:blank` with the status phrase as `title`.
 */
const GENERIC: Partial<Record<DbErrorKind, string>> = {
  invalid_request: "Bad Request",
  unauthorized: "Unauthorized",
  forbidden: "Forbidden",
  not_found: "Not Found",
  conflict: "Conflict",
  unexpected: "Internal Server Error",
};

const TITLES: { readonly [K in DbErrorKind]: string } = {
  not_found: "Not Found",
  unauthorized: "Unauthorized",
  forbidden: "Forbidden",
  conflict: "Conflict",
  foreign_key: "Referenced row missing or still referenced",
  check: "Check constraint violated",
  not_null: "Required value missing",
  exclusion: "Exclusion constraint violated",
  invalid_input: "Invalid input",
  invalid_value: "Stored value not representable",
  raised: "Request rejected",
  timeout: "Timed out",
  serialization: "Concurrent update, retry",
  network: "Service Unavailable",
  aborted: "Aborted",
  invalid_request: "Bad Request",
  validation: "Validation failed",
  multiple_rows: "More than one row matched",
  stale: "Row changed since it was read",
  max_affected: "Too many rows affected",
  rate_limited: "Quota Exceeded",
  quota_exceeded: "Quota Exceeded",
  configuration: "Setup incomplete",
  truncated: "Result truncated",
  unsupported: "Not supported by this executor",
  unexpected: "Internal Server Error",
};

/**
 * The `detail` of an error whose message came from the database or a driver,
 * which may name tables, constraints, columns or hosts. `expose` sends the raw
 * message instead.
 */
const SAFE_DETAIL: { readonly [K in DbErrorKind]: string } = {
  not_found: "The record does not exist or is not visible to the caller.",
  unauthorized: "The request needs valid credentials.",
  forbidden: "The caller may not do this.",
  conflict: "The request conflicts with an existing record.",
  foreign_key:
    "A record this one refers to is missing, or another record still refers to it.",
  check: "A value breaks a rule of the record.",
  not_null: "A required value is missing.",
  exclusion: "The record overlaps an existing one.",
  invalid_input: "A value has the wrong format.",
  invalid_value: "A stored value can't be read.",
  raised: "The request was rejected.",
  timeout: "The request took too long.",
  serialization: "The record changed during the request. Retry it.",
  network: "A service the request needs is unreachable.",
  aborted: "The request was aborted.",
  invalid_request: "The request is malformed.",
  validation: "Some values are not valid.",
  multiple_rows: "More than one record matched.",
  stale: "The record changed since it was read.",
  max_affected: "The request would change too many records.",
  rate_limited: "Too many requests.",
  quota_exceeded: "The quota is used up.",
  configuration: "The service is not set up for this request.",
  truncated: "The result is larger than one response holds.",
  unsupported: "This operation is not supported here.",
  unexpected: "The server failed to answer the request.",
};

/**
 * Kinds whose message may contain internals (SQL, hostnames) even without a
 * SQLSTATE.
 */
const INTERNAL = new Set<DbErrorKind>([
  "unexpected",
  "network",
  "invalid_request",
]);

/** Kinds a throttled request answers with. */
const THROTTLED = new Set<DbErrorKind>(["rate_limited", "quota_exceeded"]);

/**
 * The stable code of an error: its `hint` when that is a code
 * (`WEBHOOK_ENDPOINT_DISABLED`), else its `code` when that is one
 * (`MISSING_CREDENTIALS`). A SQLSTATE is never one.
 */
function stableCodeOf(
  error: Pick<DbError, "code" | "hint">,
): string | undefined {
  if (error.hint !== undefined && STABLE_CODE.test(error.hint)) {
    return error.hint;
  }

  return error.code !== undefined && STABLE_CODE.test(error.code)
    ? error.code
    : undefined;
}

/** `WEBHOOK_ENDPOINT_DISABLED` as `webhook-endpoint-disabled`. */
function kebab(code: string): string {
  return code.toLowerCase().replaceAll("_", "-");
}

/**
 * The `type` and `title` of a problem. A throttled answer at 429 uses the IANA
 * `quota-exceeded` type. One with a stable `code` gets its own URI under
 * `PROBLEM_TYPE_BASE` (`.../webhook-endpoint-disabled`). Without a code, a
 * generic kind at its default status is `about:blank` with the status phrase,
 * and any other kind its kind URI (`.../foreign-key`).
 */
export function problemType(
  kind: DbErrorKind,
  status: number = statusOf(kind),
  code?: string,
): { readonly type: string; readonly title: string } {
  if (THROTTLED.has(kind) && status === 429) {
    return { type: QUOTA_EXCEEDED_TYPE, title: "Quota Exceeded" };
  }

  if (code !== undefined && STABLE_CODE.test(code)) {
    return {
      type: `${PROBLEM_TYPE_BASE}${kebab(code)}`,
      title:
        status === statusOf(kind)
          ? TITLES[kind]
          : (STATUS_PHRASES[status] ?? TITLES[kind]),
    };
  }

  const phrase = GENERIC[kind];

  if (phrase !== undefined && status === statusOf(kind)) {
    return { type: PROBLEM_TYPE_BLANK, title: phrase };
  }

  return {
    type: `${PROBLEM_TYPE_BASE}${kind.replaceAll("_", "-")}`,
    title: TITLES[kind],
  };
}

/** A `STALE_WRITE` conflict names its own type, so a client can refetch. */
const STALE_WRITE_PROBLEM = {
  type: `${PROBLEM_TYPE_BASE}stale-write`,
  title: "Record changed since it was read",
} as const;

export interface ProblemOptions {
  /** URI reference for this occurrence, e.g. the request path. */
  readonly instance?: string;
  /**
   * Send the raw database message, the SQLSTATE, the Postgres hint and the
   * constraint and column names. Defaults to false; the adapters turn it on in
   * development (`exposeErrors`).
   */
  readonly expose?: boolean;
}

/**
 * Rewrites the Problem Details a block answers with into the app's own error
 * body, such as its `type` URIs and error codes. The status, `Retry-After` and
 * `WWW-Authenticate` headers stay as they are.
 */
export type ProblemFormat = (
  problem: ProblemDetails,
  error: DbError,
) => Readonly<Record<string, unknown>>;

/** The `problem` option of the blocks that answer HTTP requests. */
export interface BlockProblemOptions {
  /**
   * The app's error body for the block's error responses. Defaults to RFC 9457
   * Problem Details.
   */
  readonly problem?: ProblemFormat;
}

export interface ProblemResponseOptions extends ProblemOptions {
  readonly headers?: ConstructorParameters<typeof Headers>[0];
  /** `realm` of the RFC 6750 challenge on 401. */
  readonly realm?: string;
  /**
   * The URL of the protected resource metadata (RFC 9728), sent as
   * `resource_metadata` in the Bearer challenge of a 401 or a scope 403.
   */
  readonly resourceMetadata?: string;
  /** Rewrites the body; see `ProblemFormat`. */
  readonly format?: ProblemFormat | undefined;
}

/**
 * Whether the error's message was written for the caller: one with a stable
 * code, one an app or block raised on purpose (`raised`), or one built in
 * TypeScript without a SQLSTATE. Database and driver messages are not.
 */
function authored(error: DbError): boolean {
  if (stableCodeOf(error) !== undefined || error.kind === "raised") {
    return true;
  }

  if (INTERNAL.has(error.kind)) {
    return false;
  }

  return error.code === undefined || !SQLSTATE.test(error.code);
}

function safeDetail(error: DbError): string {
  const sentence = SAFE_DETAIL[error.kind];

  if ("retryAfter" in error) {
    return `${sentence} Retry in ${String(error.retryAfter)} seconds.`;
  }

  return sentence;
}

/** The quota policy a throttled error names: its `policy`, or the meter. */
function policyOf(error: DbError): string | undefined {
  if (error.kind === "rate_limited") {
    return error.policy;
  }

  if (error.kind === "quota_exceeded") {
    return error.policy ?? error.meter;
  }

  return undefined;
}

/** A validation issue as an entry of the problem's `errors`. */
function problemErrorOf({ message, path }: ValidationIssue): ProblemError {
  return {
    detail: message,
    ...(path === undefined || path.length === 0
      ? {}
      : {
          pointer: `#${encodeURI(jsonPointer(...path.map((key) => (typeof key === "number" ? key : String(key)))))}`,
        }),
  };
}

/** Converts a `DbError` to Problem Details. */
export function toProblem(
  error: DbError,
  options: ProblemOptions = {},
): ProblemDetails {
  const expose = options.expose === true;
  const code = stableCodeOf(error);

  const problem: Record<string, unknown> = {
    ...(isStaleWrite(error)
      ? STALE_WRITE_PROBLEM
      : problemType(error.kind, error.status, code)),
    status: error.status,
    kind: error.kind,
  };

  problem["detail"] =
    expose || authored(error) ? error.message : safeDetail(error);

  if (options.instance) {
    problem["instance"] = options.instance;
  }

  if (code !== undefined) {
    problem["code"] = code;
  }

  if (expose) {
    if (error.code !== undefined && error.code !== code) {
      problem["sqlstate"] = error.code;
    }

    if (error.hint && error.hint !== code) {
      problem["hint"] = error.hint;
    }

    if ("constraint" in error && error.constraint) {
      problem["constraint"] = error.constraint;
    }

    if ("columns" in error) {
      problem["columns"] = error.columns;
    }

    if ("column" in error && error.column) {
      problem["column"] = error.column;
    }
  }

  if ("issues" in error) {
    problem["issues"] = error.issues;
    problem["errors"] = error.issues.map(problemErrorOf);
  }

  if ("fields" in error) {
    problem["fields"] = error.fields;
  }

  if ("required" in error) {
    problem["required"] = error.required;
  }

  if ("scopes" in error) {
    problem["scopes"] = error.scopes;
  }

  if ("permission" in error) {
    problem["permission"] = error.permission;
  }

  if ("permissions" in error) {
    problem["permissions"] = error.permissions;
  }

  if ("approval" in error) {
    problem["approval"] = error.approval;
  }

  if ("retryAfter" in error) {
    problem["retryAfter"] = error.retryAfter;
  }

  const policy = policyOf(error);

  if (policy !== undefined && error.status === 429) {
    problem["violated-policies"] = [policy];
  }

  if ("meter" in error) {
    problem["meter"] = error.meter;
  }

  if ("limit" in error) {
    problem["limit"] = error.limit;
  }

  if ("maxAffected" in error) {
    problem["maxAffected"] = error.maxAffected;
  }

  // SAFETY: the fields were copied from a DbError, whose shape matches ProblemDetails.
  // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- the fields were copied from a DbError, whose shape matches ProblemDetails.
  return problem as unknown as ProblemDetails;
}

/**
 * `value` as a quoted-string. RFC 6750 values (realm, scope) can't hold `"` or
 * `\`, so they are dropped rather than escaped.
 */
function quoted(value: string): string {
  return `"${value.replaceAll(/["\\]/g, "")}"`;
}

/** Codes of a 401 for a request that sent no credentials at all. */
const NO_CREDENTIALS: ReadonlySet<string> = new Set([
  "MISSING_CREDENTIALS",
  "API_KEY_REQUIRED",
]);

/** The Bearer challenge of a 401, or of a 403 for a missing scope. */
function bearerChallenge(
  error: DbError,
  options: ProblemResponseOptions,
): string | undefined {
  const params = [`realm=${quoted(options.realm ?? "supabase")}`];

  if (error.status === 401) {
    // RFC 6750 section 3.1: a request without credentials gets no error code.
    if (!NO_CREDENTIALS.has(error.code ?? "")) {
      params.push('error="invalid_token"');
    }
  } else if ("scopes" in error && error.code === "INSUFFICIENT_SCOPE") {
    params.push(
      'error="insufficient_scope"',
      `scope=${quoted(error.scopes.join(" "))}`,
    );
  } else {
    return undefined;
  }

  if (options.resourceMetadata !== undefined) {
    params.push(`resource_metadata=${quoted(options.resourceMetadata)}`);
  }

  return `Bearer ${params.join(", ")}`;
}

/** The `RateLimit` and `RateLimit-Policy` fields of a throttled error. */
function throttleHeaders(error: DbError, headers: Headers): void {
  const policy = policyOf(error);

  if (
    policy === undefined ||
    error.status !== 429 ||
    !isRateLimitPolicyName(policy)
  ) {
    return;
  }

  const retryAfter = "retryAfter" in error ? error.retryAfter : undefined;

  if (!headers.has("ratelimit")) {
    headers.set(
      "ratelimit",
      rateLimitHeader([
        {
          policy,
          remaining: 0,
          ...(retryAfter === undefined ? {} : { reset: retryAfter }),
        },
      ]),
    );
  }

  const quota =
    "quota" in error ? error.quota : "limit" in error ? error.limit : undefined;

  const window = "window" in error ? error.window : undefined;

  if (quota !== undefined && quota >= 0 && !headers.has("ratelimit-policy")) {
    headers.set(
      "ratelimit-policy",
      rateLimitPolicyHeader([
        {
          name: policy,
          quota,
          ...(window !== undefined && window > 0 ? { window } : {}),
        },
      ]),
    );
  }
}

/**
 * An `application/problem+json` response. A 401, and a 403 for a missing OAuth
 * scope, carry an RFC 6750 `WWW-Authenticate: Bearer` challenge, unless the
 * error brings its own (`challenge`). A 429 carries `Retry-After`, and with a
 * `policy` on the error the `RateLimit` and `RateLimit-Policy` fields.
 */
export function problemResponse(
  error: DbError,
  options: ProblemResponseOptions = {},
): Response {
  const headers = new Headers(options.headers);
  headers.set("content-type", PROBLEM_CONTENT_TYPE);

  if (!headers.has("www-authenticate")) {
    const own = "challenge" in error ? error.challenge : undefined;
    const challenge = own ?? bearerChallenge(error, options);

    if (challenge !== undefined && challenge !== "") {
      headers.set("www-authenticate", challenge);
    }
  }

  if ("retryAfter" in error && !headers.has("retry-after")) {
    headers.set("retry-after", String(Math.ceil(error.retryAfter)));
  }

  throttleHeaders(error, headers);

  const problem = toProblem(error, options);
  const body = options.format ? options.format(problem, error) : problem;

  return Response.json(body, { status: error.status, headers });
}

export function isProblem(value: unknown): value is ProblemDetails {
  if (typeof value !== "object" || value === null) {
    return false;
  }

  // SAFETY: value is a non-null object here, and every field is checked below.
  const problem = value as Record<string, unknown>;

  return (
    typeof problem["type"] === "string" &&
    typeof problem["status"] === "number" &&
    typeof problem["title"] === "string"
  );
}

function isKind(value: unknown): value is DbErrorKind {
  return typeof value === "string" && value in TITLES;
}

/** Turns a Problem Details body back into a `DbError` (client side). */
export function fromProblem(problem: ProblemDetails): DbError {
  const kind = isKind(problem.kind) ? problem.kind : "unexpected";
  const extra: Record<string, unknown> = { status: problem.status };

  for (const key of [
    "hint",
    "constraint",
    "columns",
    "column",
    "fields",
    "required",
    "scopes",
    "permission",
    "permissions",
    "approval",
    "retryAfter",
    "meter",
    "limit",
    "maxAffected",
  ] as const) {
    if (problem[key] !== undefined) {
      extra[key] = problem[key];
    }
  }

  // A stable `code` is the hint a block raised; a body from an older server
  // carries the SQLSTATE in `code` instead.
  const code = typeof problem.code === "string" ? problem.code : undefined;
  const stable = code !== undefined && STABLE_CODE.test(code);

  if (stable && extra["hint"] === undefined) {
    extra["hint"] = code;
  }

  const sqlstate = problem.sqlstate ?? (stable ? undefined : code);

  if (sqlstate !== undefined) {
    extra["code"] = sqlstate;
  }

  const policies = problem["violated-policies"];

  if (
    (kind === "rate_limited" || kind === "quota_exceeded") &&
    Array.isArray(policies) &&
    typeof policies[0] === "string"
  ) {
    extra["policy"] = policies[0];
  }

  extra["issues"] = problem.issues ?? [];

  if (kind !== "validation") {
    delete extra["issues"];
  }

  // SAFETY: extra holds the extension fields of the problem, which are optional
  // on every DbError kind.
  return dbError(
    kind,
    problem.detail ?? problem.title,
    extra as DbErrorKinds["validation"],
  );
}

/**
 * A problem that means only its HTTP status (`about:blank` with the status
 * phrase as `title`), such as a `405` or a `413`. `detail` should be written
 * for the caller, never a raw error message. A `401` carries a Bearer challenge
 * unless `headers` sets one.
 */
export function statusProblem(
  status: number,
  options: ProblemResponseOptions & { readonly detail?: string } = {},
): Response {
  const error = {
    ...dbErrorOfStatus(status, options.detail ?? statusPhrase(status) ?? ""),
    status,
  };

  const headers = new Headers(options.headers);
  headers.set("content-type", PROBLEM_CONTENT_TYPE);

  if (status === 401 && !headers.has("www-authenticate")) {
    headers.set(
      "www-authenticate",
      bearerChallenge({ ...error, code: "MISSING_CREDENTIALS" }, options) ??
        "Bearer",
    );
  }

  const problem: ProblemDetails = {
    type: PROBLEM_TYPE_BLANK,
    title:
      statusPhrase(status) ?? (status >= 500 ? "Server Error" : "Client Error"),
    status,
    kind: error.kind,
    ...(options.detail === undefined ? {} : { detail: options.detail }),
    ...(options.instance === undefined ? {} : { instance: options.instance }),
  };

  const body = options.format ? options.format(problem, error) : problem;

  return Response.json(body, { status, headers });
}

/** A `404` problem for a path no route matches. */
export function problemNotFound(
  options: Omit<ProblemResponseOptions, "realm" | "resourceMetadata"> & {
    readonly detail?: string;
  } = {},
): Response {
  return statusProblem(404, {
    detail: "No route matches this path.",
    ...options,
  });
}

/** A `405` problem whose `Allow` lists the methods the route does accept. */
export function methodNotAllowed(
  allowed: readonly string[],
  options: Omit<ProblemResponseOptions, "realm" | "resourceMetadata"> = {},
): Response {
  const headers = new Headers(options.headers);
  headers.set("allow", allowed.join(", "));

  return statusProblem(405, {
    detail: `This route accepts ${allowed.length === 0 ? "no method" : allowed.join(", ")}.`,
    ...options,
    headers,
  });
}
