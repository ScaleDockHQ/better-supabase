import { describe, expect, it } from "vitest";

import type { Executor } from "../../src/core/executor.ts";

import { createSupabase } from "../../src/core/define.ts";
import { explainQueries } from "../../src/core/explain.ts";
import { ok } from "../../src/core/result.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const betterSupabase = createSupabase(schema);
const PLAN = [{ Plan: { "Node Type": "Seq Scan", "Plan Rows": 3 } }];

describe("explainQueries", () => {
  it("asks for the plan of each request and reads no rows", async () => {
    const { client, requests } = capturingClient(() => ({ body: PLAN }));
    const db = betterSupabase.connect(client);

    const result = await explainQueries(db, async (db) => {
      await db.customers.list({ where: { status: "active" } });
      await db.tags.count();
    });

    expect(result.ok && result.data).toEqual([
      { table: "customers", kind: "select", plan: PLAN },
      { table: "tags", kind: "select", plan: PLAN },
    ]);
    expect(requests[0]?.headers.get("accept")).toContain(
      "application/vnd.pgrst.plan+json",
    );
    expect(requests[0]?.params.get("status")).toBe("eq.active");
  });

  it("passes the EXPLAIN options and explains writes without analyze", async () => {
    const { client, requests } = capturingClient(() => ({ body: PLAN }));
    const db = betterSupabase.connect(client);

    const read = await explainQueries(
      db,
      (db) => db.customers.list({ limit: 1 }),
      { analyze: true, verbose: true },
    );

    expect(read.ok).toBe(true);
    expect(requests[0]?.headers.get("accept")).toContain(
      "options=analyze|verbose",
    );

    const write = await explainQueries(db, (db) =>
      db.tags.delete({ where: { name: "old" } }),
    );

    expect(write.ok && write.data[0]?.kind).toBe("delete");
    expect(requests[1]?.method).toBe("DELETE");

    const analyzed = await explainQueries(
      db,
      (db) => db.tags.delete({ where: { name: "old" } }),
      { analyze: true },
    );

    expect(analyzed.ok ? undefined : analyzed.error.kind).toBe(
      "invalid_request",
    );
    expect(requests).toHaveLength(2);
  });

  it("hints at db-plan-enabled when PostgREST serves no plans", async () => {
    const { client } = capturingClient(() => ({
      status: 406,
      body: {
        code: "PGRST107",
        message: "None of these media types are available",
        details: null,
        hint: null,
      },
    }));

    const result = await explainQueries(betterSupabase.connect(client), (db) =>
      db.customers.list(),
    );

    expect(result.ok ? undefined : result.error.hint).toContain(
      "db_plan_enabled",
    );
  });

  it("fails with unsupported on an executor without explain", async () => {
    const executor: Executor = {
      name: "custom",
      execute: () => Promise.resolve(ok({ rows: [], count: 0 })),
    };

    const result = await explainQueries(
      betterSupabase.connect(executor),
      (db) => db.customers.list(),
    );

    expect(result.ok ? undefined : result.error.kind).toBe("unsupported");
  });
});
