import { describe, expect, it } from "vitest";

import {
  isPostgrestErrorCode,
  isPostgrestJwtError,
  POSTGREST_ERRORS,
  postgrestErrorCode,
} from "../../src/core/postgrest-codes.ts";

describe("PostgREST error codes", () => {
  it("lists the codes callers branch on, with their HTTP status", () => {
    expect(POSTGREST_ERRORS.PGRST116).toEqual({
      status: 406,
      meaning: "singular",
    });
    expect(POSTGREST_ERRORS.PGRST003.status).toBe(504);
    expect(POSTGREST_ERRORS.PGRST202.meaning).toBe("function_missing");
    expect(POSTGREST_ERRORS.PGRST205.meaning).toBe("table_missing");
    expect(Object.isFrozen(POSTGREST_ERRORS)).toBe(true);
  });

  it("reads the code of a PostgrestError, a DbError or a body", () => {
    expect(postgrestErrorCode({ code: "PGRST103", message: "" })).toBe(
      "PGRST103",
    );
    expect(postgrestErrorCode({ kind: "not_found", code: "PGRST116" })).toBe(
      "PGRST116",
    );
    expect(postgrestErrorCode({ code: "23505" })).toBeUndefined();
    expect(postgrestErrorCode({ code: "toString" })).toBeUndefined();
    expect(postgrestErrorCode(null)).toBeUndefined();
    expect(isPostgrestErrorCode("PGRST205")).toBe(true);
    expect(isPostgrestErrorCode("PGRST999")).toBe(false);
  });

  it("names the JWT codes a refreshed token can fix", () => {
    expect(isPostgrestJwtError({ code: "PGRST303" })).toBe(true);
    expect(isPostgrestJwtError({ code: "PGRST301" })).toBe(true);
    expect(isPostgrestJwtError({ code: "PGRST300" })).toBe(false);
    expect(isPostgrestJwtError({ code: "PGRST116" })).toBe(false);
  });
});
