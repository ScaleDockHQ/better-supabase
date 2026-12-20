import { describe, expect, it } from "vitest";

import {
  dbError,
  invalidInput,
  mapDbError,
  withMaxAffected,
} from "../../src/core/errors.ts";
import {
  fromProblem,
  methodNotAllowed,
  problemNotFound,
  problemResponse,
  statusProblem,
  toProblem,
} from "../../src/core/problem.ts";

describe("a state conflict from a block function", () => {
  it("maps PT409 to a conflict that keeps the hint", () => {
    const error = mapDbError({
      code: "PT409",
      message: "this expense is already decided",
      hint: "EXPENSE_ALREADY_DECIDED",
    });

    expect(error).toMatchObject({
      kind: "conflict",
      status: 409,
      hint: "EXPENSE_ALREADY_DECIDED",
    });
    expect(problemResponse(error).status).toBe(409);
  });
});

describe("a setup error from a block function", () => {
  it("maps BSCFG to a configuration error that keeps the hint", () => {
    const error = mapDbError({
      code: "BSCFG",
      message:
        "the organization has no journal of the type this document books in",
      hint: "ACCOUNTING_JOURNAL_NOT_FOUND",
    });

    expect(error).toMatchObject({
      kind: "configuration",
      status: 409,
      hint: "ACCOUNTING_JOURNAL_NOT_FOUND",
    });
    expect(problemResponse(error).status).toBe(409);
    expect(toProblem(error)).toMatchObject({
      type: "https://bettersupabase.com/problems/accounting-journal-not-found",
      title: "Setup incomplete",
      code: "ACCOUNTING_JOURNAL_NOT_FOUND",
      detail:
        "the organization has no journal of the type this document books in",
    });
    expect(toProblem(error)).not.toHaveProperty("hint");
    expect(toProblem(error)).not.toHaveProperty("sqlstate");
    expect(toProblem(error, { expose: true }).sqlstate).toBe("BSCFG");
  });
});

describe("rate_limited", () => {
  const error = mapDbError({
    code: "BS429",
    message: "Rate limit for * exceeded: 5 writes per 00:01:00",
    details: "Retry after 12 seconds.",
  });

  it("maps BS429 and PT429 with the seconds to wait", () => {
    expect(error).toMatchObject({
      kind: "rate_limited",
      status: 429,
      retryAfter: 12,
    });
    expect(mapDbError({ code: "PT429", message: "slow down" })).toEqual({
      kind: "rate_limited",
      status: 429,
      code: "PT429",
      message: "slow down",
    });
  });

  it("sends Retry-After and round-trips through Problem Details", async () => {
    const response = problemResponse(error);

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("12");

    const problem = toProblem(error);

    expect(problem).toMatchObject({
      type: "https://iana.org/assignments/http-problem-types#quota-exceeded",
      title: "Quota Exceeded",
      retryAfter: 12,
      detail: "Too many requests. Retry in 12 seconds.",
    });
    expect(fromProblem(await response.json())).toMatchObject({
      kind: "rate_limited",
      retryAfter: 12,
    });
  });
});

describe("quota_exceeded", () => {
  const error = mapDbError({
    code: "BSQ29",
    message: "Quota for api_calls exceeded",
    details: '{"meter":"api_calls","limit":1000,"retry_after":3600}',
    hint: "QUOTA_EXCEEDED",
  });

  it("maps BSQ29 with the meter, limit and seconds to wait", () => {
    expect(error).toMatchObject({
      kind: "quota_exceeded",
      status: 429,
      meter: "api_calls",
      limit: 1000,
      retryAfter: 3600,
    });
    expect(mapDbError({ code: "BSQ29", message: "over" })).toEqual({
      kind: "quota_exceeded",
      status: 429,
      code: "BSQ29",
      message: "over",
    });

    for (const details of ["not json", "null", '{"limit":"x"}']) {
      expect(mapDbError({ code: "BSQ29", message: "over", details })).toEqual({
        kind: "quota_exceeded",
        status: 429,
        code: "BSQ29",
        message: "over",
        details,
      });
    }
  });

  it("sends Retry-After and round-trips through Problem Details", async () => {
    const response = problemResponse(error);

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("3600");
    expect(toProblem(error)).toMatchObject({
      type: "https://iana.org/assignments/http-problem-types#quota-exceeded",
      title: "Quota Exceeded",
      code: "QUOTA_EXCEEDED",
      "violated-policies": ["api_calls"],
      meter: "api_calls",
      limit: 1000,
    });
    expect(response.headers.get("ratelimit")).toBe('"api_calls";a=0;w=3600');
    expect(response.headers.get("ratelimit-policy")).toBe('"api_calls";q=1000');
    expect(fromProblem(await response.json())).toMatchObject({
      kind: "quota_exceeded",
      meter: "api_calls",
      limit: 1000,
      retryAfter: 3600,
    });
  });
});

describe("max_affected", () => {
  const error = dbError("max_affected", "too many rows", { maxAffected: 5 });

  it("answers 400 and round-trips the limit through Problem Details", async () => {
    const response = problemResponse(error);

    expect(response.status).toBe(400);
    expect(toProblem(error)).toMatchObject({
      type: "https://bettersupabase.com/problems/max-affected",
      title: "Too many rows affected",
      kind: "max_affected",
      maxAffected: 5,
    });
    expect(fromProblem(await response.json())).toEqual(error);
  });

  it("adds the operation's limit only when the error lacks one", () => {
    const bare = dbError("max_affected", "too many rows");

    expect(withMaxAffected(bare, 3)).toEqual({ ...bare, maxAffected: 3 });
    expect(withMaxAffected(error, 3)).toBe(error);
    expect(withMaxAffected(bare, undefined)).toBe(bare);

    const other = dbError("timeout", "slow");

    expect(withMaxAffected(other, 3)).toBe(other);
  });
});

describe("forbidden permissions", () => {
  it("round-trips the keys a caller lacks through Problem Details", async () => {
    const error = dbError("forbidden", "steps need crm.read", {
      hint: "WORKFLOW_PUBLISHER_FORBIDDEN",
      permissions: ["crm.read"],
    });

    const response = problemResponse(error);

    expect(toProblem(error)).toMatchObject({ permissions: ["crm.read"] });
    expect(fromProblem(await response.json())).toEqual(error);
  });
});

describe("problemResponse format", () => {
  it("rewrites the body and keeps the status and headers", async () => {
    const response = problemResponse(
      dbError("rate_limited", "Slow down", { retryAfter: 3 }),
      {
        instance: "/api/x",
        format: (problem) => ({ error: problem.kind, at: problem.instance }),
      },
    );

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("3");
    expect(await response.json()).toEqual({
      error: "rate_limited",
      at: "/api/x",
    });
  });
});

describe("invalid_input fields", () => {
  const fields = [
    { path: ["lines", 0, "quantity"], code: "QTY_LOW", message: "Too few." },
  ];

  it("sends the fields as an extension member and reads them back", () => {
    const error = invalidInput("Check the lines", fields);
    const problem = toProblem(error);

    expect(problem).toMatchObject({ kind: "invalid_input", fields });
    expect(fromProblem(problem)).toMatchObject({
      kind: "invalid_input",
      hint: "QTY_LOW",
      fields,
    });
  });

  it("lists validation issues as errors with a JSON Pointer", () => {
    expect(
      toProblem(
        dbError("validation", "Invalid input", {
          issues: [
            { message: "Too low", path: ["lines", 0, "a/b"] },
            { message: "Expected an object" },
          ],
        }),
      ).errors,
    ).toEqual([
      { detail: "Too low", pointer: "#/lines/0/a~1b" },
      { detail: "Expected an object" },
    ]);
  });

  it("leaves the member out when the error names no field", () => {
    expect(toProblem(dbError("invalid_input", "Bad"))).not.toHaveProperty(
      "fields",
    );
  });
});

describe("throttled answers", () => {
  it("send the IANA type, violated-policies and the RateLimit fields", async () => {
    const response = problemResponse(
      dbError("rate_limited", "Slow down", {
        retryAfter: 5,
        policy: "default",
        quota: 100,
        window: 60,
      }),
    );

    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("5");
    expect(response.headers.get("ratelimit")).toBe('"default";a=0;w=5');
    expect(response.headers.get("ratelimit-policy")).toBe(
      '"default";q=100;w=60',
    );
    expect(await response.json()).toMatchObject({
      type: "https://iana.org/assignments/http-problem-types#quota-exceeded",
      title: "Quota Exceeded",
      "violated-policies": ["default"],
    });
  });

  it("keeps RateLimit fields a gate already set and skips a name that can't be one", () => {
    const kept = problemResponse(
      dbError("rate_limited", "Slow down", { retryAfter: 5, policy: "a" }),
      { headers: { ratelimit: '"a";a=0, "b";a=3' } },
    );

    expect(kept.headers.get("ratelimit")).toBe('"a";a=0, "b";a=3');
    expect(kept.headers.has("ratelimit-policy")).toBe(false);

    const odd = problemResponse(
      dbError("rate_limited", "Slow down", { policy: "café" }),
    );

    expect(odd.headers.has("ratelimit")).toBe(false);
  });

  it("reads the policy back from violated-policies", () => {
    const problem = toProblem(
      dbError("rate_limited", "Slow down", { policy: "api-key" }),
    );

    expect(fromProblem(problem)).toMatchObject({
      kind: "rate_limited",
      policy: "api-key",
    });
  });
});

describe("401 challenges", () => {
  it("adds resource_metadata to the Bearer challenge", () => {
    const response = problemResponse(
      dbError("unauthorized", "Sign in", { code: "MISSING_CREDENTIALS" }),
      {
        realm: "api",
        resourceMetadata:
          "https://api.test/.well-known/oauth-protected-resource",
      },
    );

    expect(response.headers.get("www-authenticate")).toBe(
      'Bearer realm="api", resource_metadata="https://api.test/.well-known/oauth-protected-resource"',
    );
  });

  it("uses the error's own challenge, and an empty one sends none", () => {
    expect(
      problemResponse(
        dbError("unauthorized", "Bad signature", { challenge: "Basic" }),
      ).headers.get("www-authenticate"),
    ).toBe("Basic");
    expect(
      problemResponse(
        dbError("unauthorized", "Bad signature", { challenge: "" }),
      ).headers.has("www-authenticate"),
    ).toBe(false);
  });
});

describe("status problems", () => {
  it("answers 405 with Allow and a problem body", async () => {
    const response = methodNotAllowed(["GET", "HEAD"]);

    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("GET, HEAD");
    expect(response.headers.get("content-type")).toBe(
      "application/problem+json",
    );
    expect(await response.json()).toMatchObject({
      type: "about:blank",
      title: "Method Not Allowed",
      status: 405,
    });
  });

  it("answers 404 for an unmatched path", async () => {
    const response = problemNotFound({ instance: "/nowhere" });

    expect(response.status).toBe(404);
    expect(await response.json()).toMatchObject({
      type: "about:blank",
      title: "Not Found",
      instance: "/nowhere",
    });
  });

  it("titles any status with its phrase and challenges a 401", async () => {
    const gone = statusProblem(413, { detail: "Too big." });

    expect(await gone.json()).toMatchObject({
      title: "Content Too Large",
      status: 413,
      detail: "Too big.",
    });
    expect(statusProblem(401).headers.get("www-authenticate")).toBe(
      'Bearer realm="supabase"',
    );
  });
});
