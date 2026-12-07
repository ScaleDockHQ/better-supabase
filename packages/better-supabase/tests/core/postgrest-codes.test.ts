import type { PostgrestError } from "@supabase/postgrest-js";

import { describe, expect, it } from "vitest";

import {
  isPostgrestErrorCode,
  isPostgrestJwtError,
  POSTGREST_ERROR_CODES,
  postgrestErrorCode,
} from "../../src/core/postgrest-codes.ts";

const error = (code: string): PostgrestError =>
  // SAFETY: a test value with the PostgrestError fields postgrest-js sets.
  ({ code, message: "", details: "", hint: "" }) as PostgrestError;

describe("PostgREST error codes", () => {
  it("lists the codes callers branch on", () => {
    expect(POSTGREST_ERROR_CODES).toContain("PGRST116");
    expect(isPostgrestErrorCode("PGRST205")).toBe(true);
    expect(isPostgrestErrorCode("PGRST999")).toBe(false);
  });

  it("reads the listed code of a PostgrestError", () => {
    expect(postgrestErrorCode(error("PGRST103"))).toBe("PGRST103");
    expect(postgrestErrorCode(error("23505"))).toBeUndefined();
    expect(postgrestErrorCode(null)).toBeUndefined();
  });

  it("names the JWT codes a refreshed token can fix", () => {
    expect(isPostgrestJwtError(error("PGRST303"))).toBe(true);
    expect(isPostgrestJwtError(error("PGRST301"))).toBe(true);
    expect(isPostgrestJwtError(error("PGRST300"))).toBe(false);
    expect(isPostgrestJwtError(undefined)).toBe(false);
  });
});
