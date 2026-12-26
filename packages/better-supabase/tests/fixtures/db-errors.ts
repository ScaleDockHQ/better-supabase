import type { DbErrorKind, DbErrorOf } from "../../src/core/errors.ts";

import { dbError } from "../../src/core/errors.ts";

/** One error of every kind; a new kind fails to compile until it is added. */
export const dbErrorsByKind: {
  readonly [K in DbErrorKind]: DbErrorOf<K>;
} = {
  not_found: dbError("not_found", "No row"),
  unauthorized: dbError("unauthorized", "Sign in"),
  forbidden: dbError("forbidden", "Refused"),
  conflict: dbError("conflict", "Taken", { constraint: "customers_email_key" }),
  foreign_key: dbError("foreign_key", "Missing parent"),
  check: dbError("check", "Rule broken"),
  not_null: dbError("not_null", "Missing", { column: "email" }),
  exclusion: dbError("exclusion", "Overlaps"),
  invalid_input: dbError("invalid_input", "Malformed"),
  invalid_value: dbError("invalid_value", "Infinity", { column: "ends_at" }),
  raised: dbError("raised", "Closed", { hint: "BOOKS_CLOSED" }),
  timeout: dbError("timeout", "Too slow"),
  serialization: dbError("serialization", "Concurrent update"),
  network: dbError("network", "Unreachable"),
  aborted: dbError("aborted", "Aborted"),
  invalid_request: dbError("invalid_request", "Can't run"),
  validation: dbError("validation", "Invalid", {
    issues: [{ message: "Required", path: ["email"] }],
  }),
  multiple_rows: dbError("multiple_rows", "Two rows"),
  stale: dbError("stale", "Changed"),
  max_affected: dbError("max_affected", "Too many", { maxAffected: 10 }),
  rate_limited: dbError("rate_limited", "Slow down", { retryAfter: 30 }),
  quota_exceeded: dbError("quota_exceeded", "Used up", {
    meter: "emails",
    limit: 100,
    retryAfter: 3600,
  }),
  configuration: dbError("configuration", "Not set up"),
  truncated: dbError("truncated", "Cut", { table: "customers", maxRows: 1000 }),
  unsupported: dbError("unsupported", "Not on SQLite"),
  unexpected: dbError("unexpected", "Unknown"),
};
