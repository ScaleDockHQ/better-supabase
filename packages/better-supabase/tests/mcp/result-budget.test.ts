import { describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";

import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { textResult } from "../../src/mcp/protocol.ts";
import { listWithin } from "../../src/mcp/result-budget.ts";

const failure = (error: { readonly message: string }) =>
  textResult({ failed: error.message }, true);

const budget = { maxRows: 10, maxBytes: 40 };

/** A list resource that answers each call with the next of `replies`. */
function resource(
  pagination: "cursor" | "offset",
  replies: readonly Result<unknown>[],
) {
  const queries: Record<string, unknown>[] = [];

  return {
    queries,
    handler: {
      pagination,
      execute: (
        _db: object,
        _operation: string,
        input?: { readonly query?: Record<string, unknown> },
      ): Promise<Result<unknown>> => {
        queries.push(input?.query ?? {});
        const reply = replies[queries.length - 1];

        return Promise.resolve(reply ?? ok({ items: [] }));
      },
    },
  };
}

const rows = (count: number) =>
  Array.from({ length: count }, (_, index) => ({ id: index, note: "abcdef" }));

describe("listWithin", () => {
  it("returns the failure of the first read", async () => {
    const { handler } = resource("offset", [
      err(dbError("forbidden", "no access")),
    ]);

    const result = await listWithin(handler, {}, {}, budget, failure);

    expect(result).toMatchObject({ isError: true });
    expect(result.structuredContent).toEqual({ failed: "no access" });
  });

  it("passes through a page that has no items array", async () => {
    const { handler } = resource("offset", [ok({ total: 3 })]);
    const result = await listWithin(handler, {}, {}, budget, failure);

    expect(result.structuredContent).toEqual({ total: 3 });
    expect(result.content[0]?.text).toMatch(/<untrusted-data-/);
  });

  it("caps size at maxRows and cuts a page by bytes with a size hint", async () => {
    const { handler, queries } = resource("offset", [
      ok({ items: rows(4), page: 1 }),
    ]);

    const result = await listWithin(handler, {}, { size: 50 }, budget, failure);

    expect(queries[0]).toEqual({ size: 10 });
    expect(result.structuredContent).toMatchObject({
      items: rows(1),
      truncated: { returned: 1, omitted: 3, reason: "maxBytes", maxBytes: 40 },
    });
  });

  it("reads a cursor page again at the size that fits", async () => {
    const { handler, queries } = resource("cursor", [
      ok({ items: rows(3), nextCursor: "c3" }),
      ok({ items: rows(1), nextCursor: "c1" }),
    ]);

    const result = await listWithin(handler, {}, { size: 3 }, budget, failure);

    expect(queries).toEqual([{ size: 3 }, { size: 1 }]);
    expect(result.structuredContent).toMatchObject({
      items: rows(1),
      nextCursor: "c1",
      truncated: { returned: 1, omitted: 2 },
    });
  });

  it("returns the failure of the cursor re-read", async () => {
    const { handler } = resource("cursor", [
      ok({ items: rows(3) }),
      err(dbError("network", "gone")),
    ]);

    const result = await listWithin(handler, {}, {}, budget, failure);

    expect(result.structuredContent).toEqual({ failed: "gone" });
  });
});
