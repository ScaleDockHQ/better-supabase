import type { DbErrorKind } from "better-supabase";

import { BLOCK_HINT_MESSAGES } from "better-supabase/blocks/messages";

/** One entry of the problem types page: its anchor is the end of the `type`. */
export interface ProblemType {
  /** The last segment of `https://bettersupabase.com/problems/<id>`. */
  readonly id: string;
  /** The stable `code`, or the `kind` of a problem without one. */
  readonly code: string;
  readonly meaning: string;
}

const idOf = (code: string): string => code.toLowerCase().replaceAll("_", "-");

/** Kinds that answer `about:blank`, so they have no type URI of their own. */
type GenericKind =
  | "conflict"
  | "forbidden"
  | "invalid_request"
  | "not_found"
  | "unauthorized"
  | "unexpected";

const KINDS: Readonly<Record<Exclude<DbErrorKind, GenericKind>, string>> = {
  foreign_key:
    "A record this one refers to is missing, or another record still refers to it.",
  check: "A value breaks a rule of the record.",
  not_null: "A required value is missing.",
  exclusion: "The record overlaps an existing one, such as a double booking.",
  invalid_input: "A value has the wrong format; `fields` lists which.",
  invalid_value: "A stored value can't be read as its type.",
  raised: "A database function refused the request; `detail` says why.",
  timeout: "The request took too long. Retry it.",
  serialization:
    "Another write changed the record during the request. Retry it.",
  network: "The database or a service could not be reached. Retry it later.",
  aborted: "The client ended the request.",
  validation: "Values failed a schema; `errors` lists each one with a pointer.",
  multiple_rows: "More than one record matched a request for one.",
  stale: "The record changed since it was read. Read it again, then retry.",
  max_affected: "The request would change more records than it allows.",
  rate_limited: "Too many requests. Retry after `retryAfter` seconds.",
  quota_exceeded: "The quota of the meter is used up.",
  configuration: "The server is not set up for this request.",
  truncated: "The result is larger than one response holds; narrow it.",
  unsupported: "This server can't run the operation.",
};

/** Codes the server adapters set themselves, outside the blocks. */
const ADAPTER_CODES = {
  AGENT_TOOL_NOT_DELEGATED:
    "The user did not delegate this tool to the agent. The `act.tools` claim of its token lists the tools it may call.",
  ANONYMOUS_USER:
    "An anonymous user may not call this route. Sign in with an account.",
  APPROVAL_DECLINED: "The approval for this call was declined.",
  APPROVAL_REQUIRED:
    "The action waits for an approval; `approval.id` names it.",
  BULK_DUPLICATE_ID: "An id appears more than once in a bulk request.",
  CLAIMS_INVALID: "The token's claims do not match the app's claims schema.",
  CROSS_SITE_REQUEST:
    "A cross-site request used the session cookie. Send JSON or a bearer token.",
  CURSOR_INVALID:
    "The cursor is not one a page returned. Pass `nextCursor` back unchanged as `after`.",
  EXPORT_ROW_CAP: "The export holds too many rows; narrow the filters.",
  INSUFFICIENT_AAL: "The route needs a verified second factor.",
  INSUFFICIENT_SCOPE: "The token lacks an OAuth scope; `scopes` lists it.",
  INVALID_ISSUER: "The token was issued by another project.",
  INVALID_JWT: "The access token is not valid.",
  JWKS_FETCH_FAILED:
    "The signing keys could not be read, so no token can be checked. Retry it later.",
  LIST_QUERY_INVALID:
    "A list query has a parameter the list does not accept; `errors` lists each one.",
  MISSING_ROLE: "The caller's role is not one this route accepts.",
  NOT_AUTHORIZED: "The caller may not do this.",
  NO_TENANT: "The caller has no active organization. Choose one first.",
  PERMISSION_DENIED: "The caller lacks the permission in `permission`.",
  REQUEST_BODY_TOO_LARGE: "The request body is larger than the route accepts.",
  RESOURCE_UNAVAILABLE:
    "The record does not exist or is not visible to the caller.",
  RPC_UNAVAILABLE: "The database function can't be called.",
  SESSION_REVOKED: "The session was ended. Sign in again.",
  STALE_WRITE:
    "The record changed since it was read. Read it again, then retry.",
  SUPPORT_READ_ONLY: "A support session can read and not write.",
  TENANT_REQUIRED: "The request needs an active organization.",
  USER_BANNED: "The user is banned.",
  WEBHOOK_DEDUPE_FAILED:
    "The delivery's id could not be checked for a replay. Send it again.",
  WEBHOOK_REPLAYED: "The delivery was already received.",
} satisfies Readonly<Record<string, string>>;

const typesOf = (
  messages: Readonly<Record<string, string>>,
): readonly ProblemType[] =>
  Object.entries(messages)
    .map(([code, meaning]) => ({ id: idOf(code), code, meaning }))
    .toSorted((a, b) => (a.code < b.code ? -1 : 1));

/** Problems without a `code`: the type URI names the error's kind. */
export const KIND_PROBLEMS: readonly ProblemType[] = typesOf(KINDS);

const KIND_IDS: ReadonlySet<string> = new Set(
  KIND_PROBLEMS.map(({ id }) => id),
);

/**
 * Every stable code: the adapters' own and the hint codes of the blocks. A code
 * spelled as a kind (`QUOTA_EXCEEDED`) has the kind's type URI and entry.
 */
export const CODE_PROBLEMS: readonly ProblemType[] = typesOf({
  ...BLOCK_HINT_MESSAGES,
  ...ADAPTER_CODES,
}).filter(({ id }) => !KIND_IDS.has(id));
