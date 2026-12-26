import type { DbError, DbErrorKind, RawDbError } from "better-supabase";
import type { ErrorEnvelope } from "better-supabase/error-envelope";

import { dbError, mapDbError } from "better-supabase";
import { toErrorEnvelope } from "better-supabase/error-envelope";

/** One entry of the database errors page. */
export interface DatabaseError {
  /** The end of the envelope's `docsUrl`, or the database code. */
  readonly id: string;
  /** `DB.CONFLICT` for a kind, `23505` for a database code. */
  readonly label: string;
  readonly envelope: ErrorEnvelope;
}

/** Extra fields a kind needs before its error is complete. */
const EXAMPLES = {
  not_found: dbError("not_found", ""),
  unauthorized: dbError("unauthorized", ""),
  forbidden: dbError("forbidden", ""),
  conflict: dbError("conflict", ""),
  foreign_key: dbError("foreign_key", ""),
  check: dbError("check", ""),
  not_null: dbError("not_null", ""),
  exclusion: dbError("exclusion", ""),
  invalid_input: dbError("invalid_input", ""),
  invalid_value: dbError("invalid_value", ""),
  raised: dbError("raised", ""),
  timeout: dbError("timeout", ""),
  serialization: dbError("serialization", ""),
  network: dbError("network", ""),
  aborted: dbError("aborted", ""),
  invalid_request: dbError("invalid_request", ""),
  validation: dbError("validation", "", { issues: [] }),
  multiple_rows: dbError("multiple_rows", ""),
  stale: dbError("stale", ""),
  max_affected: dbError("max_affected", ""),
  rate_limited: dbError("rate_limited", ""),
  quota_exceeded: dbError("quota_exceeded", "", { retryAfter: 1 }),
  configuration: dbError("configuration", ""),
  truncated: dbError("truncated", "", { table: "", maxRows: 1000 }),
  unsupported: dbError("unsupported", ""),
  unexpected: dbError("unexpected", ""),
} satisfies Readonly<Record<DbErrorKind, DbError>>;

/** Every kind, with the guidance `toErrorEnvelope()` gives it. */
export const KIND_ERRORS: readonly DatabaseError[] = Object.values(
  EXAMPLES,
).map((error) => {
  const envelope = toErrorEnvelope(error, { expose: true });

  return { id: error.kind, label: envelope.code, envelope };
});

const RAW = {
  "42501, missing grant": {
    code: "42501",
    message: "permission denied for table invoices",
  },
  "42501, refused by a policy": {
    code: "42501",
    message: 'new row violates row-level security policy for table "invoices"',
  },
  "23505": { code: "23505" },
  "57014": { code: "57014" },
  "40P01": { code: "40P01" },
  "55P03": { code: "55P03" },
  "53300": { code: "53300" },
  "57P01": { code: "57P01" },
  "21000, no filter": {
    code: "21000",
    message: "DELETE requires a WHERE clause",
  },
  "42P01": { code: "42P01" },
  "42703": { code: "42703" },
  "42883": { code: "42883" },
  "42P17, recursive policy": {
    code: "42P17",
    message: 'infinite recursion detected in policy for relation "members"',
  },
  "25006": { code: "25006" },
  PGRST000: { code: "PGRST000" },
  PGRST002: { code: "PGRST002" },
  PGRST003: { code: "PGRST003" },
  PGRST103: { code: "PGRST103" },
  PGRST106: { code: "PGRST106" },
  PGRST116: { code: "PGRST116" },
  PGRST123: { code: "PGRST123" },
  PGRST200: { code: "PGRST200" },
  PGRST201: { code: "PGRST201" },
  PGRST202: { code: "PGRST202" },
  PGRST203: { code: "PGRST203" },
  PGRST204: { code: "PGRST204" },
  PGRST205: { code: "PGRST205" },
  PGRST300: { code: "PGRST300" },
  PGRST301: { code: "PGRST301" },
  PGRST302: { code: "PGRST302" },
  PGRST303: { code: "PGRST303" },
} satisfies Readonly<Record<string, RawDbError>>;

/** The database codes with guidance of their own. */
export const CODE_ERRORS: readonly DatabaseError[] = Object.entries(RAW)
  .toSorted(([a], [b]) => (a < b ? -1 : 1))
  .map(([label, raw]) => ({
    id: label.toLowerCase().replaceAll(/[^a-z0-9]+/g, "-"),
    label,
    envelope: toErrorEnvelope(mapDbError(raw), { expose: true }),
  }));
