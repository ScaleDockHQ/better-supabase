import { describe, expect, it } from "vitest";

import type { DbError, RawDbError } from "../../src/core/errors.ts";

import {
  DbException,
  dbError,
  invalidInput,
  mapDbError,
} from "../../src/core/errors.ts";
import { POSTGREST_ERROR_CODES } from "../../src/core/postgrest-codes.ts";
import { problemResponse, toProblem } from "../../src/core/problem.ts";
import { staleWriteError } from "../../src/core/stale-write.ts";
import {
  explainProblem,
  toErrorEnvelope,
} from "../../src/error-envelope/index.ts";
import { dbErrorsByKind } from "../fixtures/db-errors.ts";

const kinds = Object.values(dbErrorsByKind);

const exposed = (error: DbError) => toErrorEnvelope(error, { expose: true });

const ofRaw = (raw: RawDbError) => exposed(mapDbError(raw));

describe("toErrorEnvelope", () => {
  it.each(kinds)("explains $kind to a developer", (error) => {
    const envelope = exposed(error);

    expect(envelope.code).toBe(`DB.${error.kind.toUpperCase()}`);
    expect(envelope.docsUrl).toBe(
      `https://bettersupabase.com/docs/database-errors#${error.kind}`,
    );
    expect(envelope.why).toMatch(/\.$/);
    expect(envelope.fix).toMatch(/\.$/);
    expect(envelope.meta).toMatchObject({
      kind: error.kind,
      status: error.status,
    });
    expect(structuredClone(envelope)).toEqual(envelope);
    expect(JSON.parse(JSON.stringify(envelope))).toEqual(envelope);
  });

  it.each(kinds)("keeps the guidance for $kind on the server", (error) => {
    const envelope = toErrorEnvelope(error);

    expect(envelope).not.toHaveProperty("why");
    expect(envelope).not.toHaveProperty("fix");
    expect(envelope.next).toEqual([]);
    expect(envelope.message).toBe(toProblem(error).detail);
  });

  it("marks what can succeed later without a change", () => {
    const retryable = kinds
      .filter((error) => toErrorEnvelope(error).retryable)
      .map(({ kind }) => kind);

    expect(retryable).toEqual([
      "timeout",
      "serialization",
      "network",
      "rate_limited",
      "quota_exceeded",
    ]);
    expect(
      toErrorEnvelope(dbError("quota_exceeded", "Used up")).retryable,
    ).toBe(false);
  });

  it("reads the error out of a DbException", () => {
    const error = dbError("not_found", "No row");

    expect(toErrorEnvelope(new DbException(error))).toEqual(
      toErrorEnvelope(error),
    );
  });

  it("asks a person to act when only a person can", () => {
    const needs = (error: DbError) => toErrorEnvelope(error).userActionRequired;

    expect(needs(dbError("unauthorized", "Sign in"))).toBe(true);
    expect(needs(dbError("forbidden", "MFA", { required: "aal2" }))).toBe(true);
    expect(needs(dbError("forbidden", "Scope", { scopes: ["read"] }))).toBe(
      true,
    );
    expect(
      needs(dbError("forbidden", "Wait", { approval: { id: "appr_1" } })),
    ).toBe(true);
    expect(needs(dbError("forbidden", "Org", { code: "NO_TENANT" }))).toBe(
      true,
    );
    expect(needs(dbError("forbidden", "No", { permission: "a.b" }))).toBe(
      false,
    );
  });

  it("doesn't blame the user when the signing keys can't be read", () => {
    expect(
      toErrorEnvelope(
        dbError("unauthorized", "No keys", { code: "JWKS_FETCH_FAILED" }),
      ),
    ).toMatchObject({ retryable: true, userActionRequired: false });
  });
});

describe("guidance per database code", () => {
  it("tells a missing grant from a policy that refuses", () => {
    const grant = ofRaw({
      code: "42501",
      message: "permission denied for table invoices",
      hint: "Grant the required privileges to the current role with: GRANT SELECT ON public.invoices TO anon;",
    });

    const policy = ofRaw({
      code: "42501",
      message:
        'new row violates row-level security policy for table "invoices"',
    });

    expect(grant).toMatchObject({
      severity: "error",
      message: "The database role has no privilege on the table invoices.",
      meta: { refusedBy: "grant", objectType: "table", object: "invoices" },
    });
    expect(grant.next.map(({ command }) => command)).toEqual([
      "better-supabase add grants",
      "better-supabase doctor",
    ]);
    expect(policy).toMatchObject({
      severity: "warning",
      message: "Row level security refused the write to the table invoices.",
      meta: { refusedBy: "policy", object: "invoices" },
    });
  });

  it("names the right grant for a function", () => {
    const { fix, meta } = ofRaw({
      code: "42501",
      message: "permission denied for function close_books",
    });

    expect(fix).toContain("Grant execute on the function");
    expect(meta["object"]).toBe("close_books");
  });

  it("leaves a refusal an app function raised to its own words", () => {
    expect(
      ofRaw({
        code: "42501",
        message: "only an owner may close the books",
        hint: "OWNER_REQUIRED",
      }),
    ).toMatchObject({
      message: "only an owner may close the books",
      meta: { reason: "OWNER_REQUIRED" },
    });
  });

  it.each([
    [
      {
        code: "PGRST202",
        message:
          "Could not find the function public.close_books(p_year) in the schema cache",
      },
      { objectType: "function", object: "public.close_books" },
    ],
    [
      {
        code: "PGRST204",
        message:
          "Could not find the 'due_on' column of 'invoices' in the schema cache",
      },
      { objectType: "column", object: "due_on", table: "invoices" },
    ],
    [
      {
        code: "PGRST205",
        message:
          "Could not find the table 'public.invoices' in the schema cache",
      },
      { objectType: "table", object: "public.invoices" },
    ],
  ])("points $0.code at the schema cache", (raw, meta) => {
    const envelope = ofRaw(raw);

    expect(envelope.fix).toContain("notify pgrst, 'reload schema'");
    expect(envelope.meta).toMatchObject(meta);
  });

  it("reads the two tables of a missing relationship", () => {
    expect(
      ofRaw({
        code: "PGRST200",
        message:
          "Could not find a relationship between 'invoices' and 'customers' in the schema cache",
      }).meta,
    ).toMatchObject({ table: "invoices", object: "customers" });
  });

  it("explains a policy that reads its own table", () => {
    expect(
      ofRaw({
        code: "42P17",
        message: 'infinite recursion detected in policy for relation "members"',
      }),
    ).toMatchObject({
      code: "DB.UNEXPECTED",
      message: "A row level security policy reads its own table.",
      meta: { object: "members" },
    });
  });

  it.each(["55P03", "53300", "57P01", "57P03"])(
    "marks %s, which has no kind of its own, as retryable",
    (code) => {
      expect(toErrorEnvelope(mapDbError({ code, message: "x" }))).toMatchObject(
        { code: "DB.UNEXPECTED", retryable: true },
      );
    },
  );

  it("separates one row too many from none for PGRST116", () => {
    const none = ofRaw({ code: "PGRST116", message: "0 rows" });

    const many = ofRaw({
      code: "PGRST116",
      message: "JSON object requested",
      details: "Results contain multiple rows",
    });

    expect(none.code).toBe("DB.NOT_FOUND");
    expect(none.why).toContain("matched no row");
    expect(many.code).toBe("DB.MULTIPLE_ROWS");
    expect(many.why).toContain("matched more than one");
  });

  it("explains safeupdate and leaves another 21000 to its kind", () => {
    expect(
      ofRaw({ code: "21000", message: "DELETE requires a WHERE clause" })
        .message,
    ).toBe("The database refused a write without a filter.");
    expect(
      ofRaw({
        code: "21000",
        message: "more than one row returned by a subquery",
      }).message,
    ).toBe("The server failed to answer the request.");
  });

  it("covers every PostgREST code that callers branch on", () => {
    const generic = POSTGREST_ERROR_CODES.filter((code) => {
      const error = mapDbError({ code, message: "x" });

      return exposed(error).why === exposed(dbError(error.kind, "x")).why;
    });

    expect(generic).toEqual([]);
  });

  it("points a stale write at the newer row", () => {
    expect(exposed(staleWriteError("Changed"))).toMatchObject({
      code: "DB.CONFLICT",
      meta: { reason: "STALE_WRITE" },
    });
    expect(exposed(staleWriteError("Changed")).fix).toContain("again");
  });
});

describe("what an envelope never holds", () => {
  const SECRET = "ada@example.com";

  const leaking: readonly RawDbError[] = [
    {
      code: "23505",
      message:
        'duplicate key value violates unique constraint "customers_email_key"',
      details: `Key (email)=(${SECRET}) already exists.`,
    },
    {
      code: "23514",
      message:
        'new row for relation "customers" violates check constraint "c_check"',
      details: `Failing row contains (1, ${SECRET}).`,
    },
    {
      code: "22P02",
      message: `invalid input syntax for type uuid: "${SECRET}"`,
    },
    {
      code: "PGRST100",
      message: `"failed to parse filter (eq.${SECRET})"`,
      details: `unexpected ${SECRET}`,
    },
    { code: "42601", message: `syntax error at or near "${SECRET}"` },
    { code: "42P01", message: "x", hint: SECRET, details: SECRET },
    { message: `fetch failed: postgres://user:${SECRET}@db.host` },
    {
      code: "42501",
      message: "refused",
      hint: `Row of ${SECRET}`,
      details: SECRET,
    },
  ];

  it.each(leaking)("the values in a $code error", (raw) => {
    const error = mapDbError(raw);

    expect(JSON.stringify(exposed(error))).not.toContain(SECRET);
    expect(JSON.stringify(toErrorEnvelope(error))).not.toContain(SECRET);
  });

  it("the messages of a validation issue", () => {
    const envelope = exposed(
      dbError("validation", "Invalid", {
        issues: [{ message: `${SECRET} is taken`, path: ["people", 0, "a/b"] }],
      }),
    );

    expect(JSON.stringify(envelope)).not.toContain(SECRET);
    expect(envelope.meta["pointers"]).toEqual(["#/people/0/a~1b"]);
  });

  it("the messages of a rejected field", () => {
    const envelope = exposed(
      invalidInput("Invalid", [
        { path: ["email"], code: "EMAIL_TAKEN", message: `${SECRET} is taken` },
      ]),
    );

    expect(JSON.stringify(envelope)).not.toContain(SECRET);
    expect(envelope.meta["fields"]).toEqual([
      { pointer: "#/email", code: "EMAIL_TAKEN" },
    ]);
  });

  it("database names, unless it is exposed", () => {
    const error = mapDbError({
      code: "23505",
      message:
        'duplicate key value violates unique constraint "customers_email_key"',
      details: "Key (email)=(x) already exists.",
    });

    expect(toErrorEnvelope(error).meta).toEqual({
      kind: "conflict",
      status: 409,
    });
    expect(exposed(error).meta).toEqual({
      kind: "conflict",
      status: 409,
      sqlstate: "23505",
      constraint: "customers_email_key",
      columns: ["email"],
    });
  });
});

describe("explainProblem", () => {
  const error = mapDbError({
    code: "42501",
    message: "permission denied for table invoices",
  });

  it("adds what a client can use and leaves the problem as it is", async () => {
    const response = problemResponse(error, { format: explainProblem() });

    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({
      ...toProblem(error),
      docsUrl: "https://bettersupabase.com/docs/database-errors#forbidden",
      retryable: false,
      userActionRequired: false,
    });
  });

  it("sends the advice about grants only when it is exposed", async () => {
    const response = problemResponse(error, {
      format: explainProblem({ expose: true }),
    });

    const body: unknown = await response.json();

    expect(body).toMatchObject({
      detail: "The caller may not do this.",
      why: expect.stringContaining("grants"),
      fix: expect.stringContaining("better-supabase add grants"),
    });
  });
});
