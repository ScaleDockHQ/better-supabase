import { describe, expect, it } from "vitest";

import type {
  PublishedRunInput,
  PublishedRunner,
} from "../../../src/blocks/saved-views/index.ts";

import {
  createPublishedFeed,
  createPublishedViews,
  createSavedViews,
  projectRow,
  publishedCsv,
  publishedOData,
  publishedTool,
  publishedViewOf,
  signFeedToken,
  verifyFeedToken,
} from "../../../src/blocks/saved-views/index.ts";
import { AsyncResult, ok } from "../../../src/core/result.ts";

const SECRET = "a-feed-secret-that-is-long-enough-to-sign";

const view = publishedViewOf({
  id: "v1",
  list: "invoices",
  name: "Open invoices",
  toolName: "open_invoices",
  description: "Invoices that are not paid.",
  version: 2,
  columns: [
    { name: "number", type: "text" },
    { name: "customer.name", type: "text" },
    { name: "total", type: "number" },
    { name: "bogus", type: "nope" },
  ],
  rowCap: 2,
  state: { query: { filters: { status: ["open"] } } },
  publishedAt: "2027-01-01T00:00:00Z",
});

const rows = [
  { number: "=1+1", customer: { name: "A, Inc" }, total: 10, secret: "x" },
  { number: "F2", customer: { name: 'B "Co"' }, total: 20, secret: "y" },
  { number: "F3", customer: { name: "C" }, total: 30, secret: "z" },
];

function fakeViews(published = [view]) {
  const logs: { id: string; rows: number; channel: string }[] = [];

  return {
    logs,
    views: {
      published: () => AsyncResult.ok(published),
      getPublished: ({ toolName }: { toolName: string }) => {
        const found = published.find((item) => item.toolName === toolName);

        return found
          ? AsyncResult.ok(found)
          : AsyncResult.err<typeof view>({
              kind: "not_found",
              message: "none",
              status: 404,
            });
      },
      logRun: (input: { id: string; rows: number; channel: string }) => {
        logs.push(input);

        return AsyncResult.ok(true);
      },
    },
  };
}

describe("published view rows", () => {
  it("drops an unknown column type when it parses a row", () => {
    expect(view.columns.map((column) => column.name)).toEqual([
      "number",
      "customer.name",
      "total",
    ]);
  });

  it("keeps only the published columns and reads dotted paths", () => {
    expect(projectRow(rows[0] ?? {}, view.columns)).toEqual({
      number: "=1+1",
      "customer.name": "A, Inc",
      total: 10,
    });
    expect(projectRow({}, view.columns)).toEqual({
      number: null,
      "customer.name": null,
      total: null,
    });
  });

  it("does not read inherited keys", () => {
    expect(projectRow({}, [{ name: "constructor", type: "text" }])).toEqual({
      constructor: null,
    });
  });
});

describe("createPublishedViews", () => {
  const seen: PublishedRunInput[] = [];

  const runner: PublishedRunner = (input) => {
    seen.push(input);

    return Promise.resolve(
      ok({ items: rows, hasMore: true, nextCursor: ["c1"] }),
    );
  };

  it("lists a tool only for lists the caller can read and a runner serves", async () => {
    const { views } = fakeViews();

    const all = await createPublishedViews({
      views,
      runners: { invoices: runner },
    }).tools({ organizationId: "o1" });

    expect(all.ok && all.data.map((tool) => tool.name)).toEqual([
      "open_invoices",
    ]);

    const denied = await createPublishedViews({
      views,
      runners: { invoices: runner },
      canRead: (list) => list !== "invoices",
    }).tools({ organizationId: "o1" });

    expect(denied.ok && denied.data).toEqual([]);

    const unserved = await createPublishedViews({ views, runners: {} }).tools({
      organizationId: "o1",
    });

    expect(unserved.ok && unserved.data).toEqual([]);
  });

  it("runs the view's query, caps rows, projects columns and logs the read", async () => {
    const { views, logs } = fakeViews();

    const result = await createPublishedViews({
      views,
      runners: { invoices: runner },
    }).run({ organizationId: "o1", toolName: "open_invoices", channel: "mcp" });

    expect(result.ok).toBe(true);

    if (!result.ok) {
      return;
    }

    expect(seen.at(-1)?.query).toEqual({ filters: { status: ["open"] } });
    expect(seen.at(-1)?.limit).toBe(2);
    expect(result.data.rows).toHaveLength(2);
    expect(result.data.rows[0]).not.toHaveProperty("secret");
    expect(result.data.hasMore).toBe(true);
    expect(result.data.version).toBe(2);
    expect(logs).toEqual([{ id: "v1", rows: 2, channel: "mcp" }]);
  });

  it("refuses a limit above the cap and an unpublished tool", async () => {
    const { views, logs } = fakeViews();

    const published = createPublishedViews({
      views,
      runners: { invoices: runner },
    });

    const tooMany = await published.run({
      organizationId: "o1",
      toolName: "open_invoices",
      limit: 3,
    });

    expect(!tooMany.ok && tooMany.error.kind).toBe("validation");

    const gone = await createPublishedViews({
      views: fakeViews([]).views,
      runners: { invoices: runner },
    }).run({ organizationId: "o1", toolName: "open_invoices" });

    expect(!gone.ok && gone.error.kind).toBe("not_found");
    expect(logs).toEqual([]);
  });

  it("returns no rows when the log fails", async () => {
    const { views } = fakeViews();

    const result = await createPublishedViews({
      views: {
        ...views,
        logRun: () =>
          AsyncResult.err({ kind: "forbidden", message: "no", status: 403 }),
      },
      runners: { invoices: runner },
    }).run({ organizationId: "o1", toolName: "open_invoices" });

    expect(!result.ok && result.error.kind).toBe("forbidden");
  });

  it("describes a tool as read-only with the column schema", () => {
    const tool = publishedTool(view);

    expect(tool.annotations).toEqual({ readOnlyHint: true });
    expect(tool.inputSchema).toMatchObject({
      properties: { limit: { maximum: 2 } },
    });
    expect(JSON.stringify(tool.outputSchema)).toContain("customer.name");
  });
});

describe("feed formats", () => {
  const page = {
    toolName: "open_invoices",
    version: 2,
    columns: view.columns,
    rows: rows.slice(0, 2).map((row) => projectRow(row, view.columns)),
    hasMore: false,
    nextCursor: null,
  };

  it("writes RFC 4180 CSV and defuses formulas in text cells", () => {
    expect(publishedCsv(page)).toBe(
      [
        "number,customer.name,total",
        `'=1+1,"A, Inc",10`,
        `F2,"B ""Co""",20`,
        "",
      ].join("\r\n"),
    );
  });

  it("writes an OData-style feed with a next link", () => {
    expect(
      publishedOData(page, { url: "https://x/feeds", nextLink: "https://x/n" }),
    ).toMatchObject({
      "@odata.context": "https://x/feeds/$metadata#open_invoices",
      "@odata.nextLink": "https://x/n",
      value: page.rows,
    });
  });
});

describe("feed tokens", () => {
  const claims = {
    organizationId: "o1",
    toolNames: ["open_invoices"],
    expiresAt: 2000,
  };

  it("round-trips, and rejects a bad signature, a changed payload and an expired token", async () => {
    const token = await signFeedToken({ secret: SECRET, claims });

    expect(await verifyFeedToken({ secret: SECRET, token, now: 1000 })).toEqual(
      { ok: true, data: claims, error: null },
    );

    const other = await verifyFeedToken({
      secret: `${SECRET}-other`,
      token,
      now: 1000,
    });

    expect(other.ok).toBe(false);

    const [, signature] = token.split(".");
    const forged = `${btoa(JSON.stringify({ v: 1, org: "o2", exp: 9999 }))}.${signature}`;

    expect(
      (await verifyFeedToken({ secret: SECRET, token: forged, now: 1000 })).ok,
    ).toBe(false);
    expect(
      (await verifyFeedToken({ secret: SECRET, token, now: 2000 })).ok,
    ).toBe(false);
    expect(
      (await verifyFeedToken({ secret: SECRET, token: "nope", now: 1 })).ok,
    ).toBe(false);
  });

  it("refuses a short secret", async () => {
    await expect(signFeedToken({ secret: "short", claims })).rejects.toThrow(
      /at least 32/u,
    );
  });
});

describe("createPublishedFeed", () => {
  const runner: PublishedRunner = () =>
    Promise.resolve(ok({ items: rows, hasMore: true, nextCursor: ["c1"] }));

  const handler = createPublishedFeed({
    secret: SECRET,
    viewsFor: () =>
      createPublishedViews({
        views: fakeViews().views,
        runners: { invoices: runner },
      }),
  });

  const far = Math.floor(Date.now() / 1000) + 3600;

  const get = async (path: string, token?: string): Promise<Response> =>
    handler(
      new Request(`https://app.test${path}`, {
        headers:
          token === undefined ? {} : { authorization: `Bearer ${token}` },
      }),
    );

  it("answers 401 without a token and 403 outside the token's tools", async () => {
    expect((await get("/feeds/open_invoices")).status).toBe(401);

    const token = await signFeedToken({
      secret: SECRET,
      claims: { organizationId: "o1", toolNames: ["other"], expiresAt: far },
    });

    expect((await get("/feeds/open_invoices", token)).status).toBe(403);
  });

  it("serves OData by default with a skiptoken link, CSV on request", async () => {
    const token = await signFeedToken({
      secret: SECRET,
      claims: { organizationId: "o1", expiresAt: far },
    });

    const odata = await get("/feeds/open_invoices", token);
    const body: unknown = await odata.json();

    expect(odata.status).toBe(200);
    expect(body).toMatchObject({
      value: [{ number: "=1+1" }, { number: "F2" }],
    });
    expect(JSON.stringify(body)).toContain("%24skiptoken");

    const csv = await get("/feeds/open_invoices?format=csv", token);

    expect(csv.headers.get("content-type")).toContain("text/csv");
    expect(await csv.text()).toContain("number,customer.name,total");

    const bad = await get("/feeds/open_invoices?format=xml", token);

    expect(bad.status).toBe(400);
  });

  it("lists the feeds the token covers", async () => {
    const token = await signFeedToken({
      secret: SECRET,
      claims: { organizationId: "o1", expiresAt: far },
    });

    const index: unknown = await (await get("/feeds", token)).json();

    expect(index).toMatchObject({ value: [{ name: "open_invoices" }] });
  });
});

describe("saved views client publishing", () => {
  it("calls the publish functions with their arguments", async () => {
    const calls: { fn: string; args: Record<string, unknown> }[] = [];

    const client = createSavedViews({
      transport: {
        call(_schema: string, fn: string, args: Record<string, unknown>) {
          calls.push({ fn, args });

          return Promise.resolve(
            fn === "publish_view"
              ? {
                  id: "v1",
                  list: "invoices",
                  name: "n",
                  toolName: "open_invoices",
                  description: "d",
                  version: 1,
                  columns: [{ name: "number", type: "text" }],
                  rowCap: 1000,
                  state: {},
                }
              : true,
          );
        },
      },
      schema: "app",
    });

    const published = await client.publish({
      id: "v1",
      toolName: "open_invoices",
      description: "d",
      columns: [{ name: "number", type: "text" }],
    });

    expect(published.ok && published.data.rowCap).toBe(1000);
    expect(calls[0]).toEqual({
      fn: "publish_view",
      args: {
        view_id: "v1",
        tool_name: "open_invoices",
        description: "d",
        columns: [{ name: "number", type: "text" }],
        row_cap: null,
        version: null,
      },
    });

    await client.unpublish("v1");
    await client.logRun({ id: "v1", rows: 3, channel: "csv" });

    expect(calls.slice(1).map((call) => call.fn)).toEqual([
      "unpublish_view",
      "log_view_run",
    ]);
  });
});
