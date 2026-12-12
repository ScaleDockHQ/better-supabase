import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createReports } from "../../../src/blocks/reports/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-10-22T10:00:00.123456Z";

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

function claims(
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "holder" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
}

const DEFINITION = {
  entity: "invoice",
  rows: [],
  measures: [{ agg: "count" as const }],
};

const REPORT = {
  id: "r1",
  organizationId: "org-1",
  name: "By status",
  entity: "invoice",
  definition: DEFINITION,
  visibility: "private",
  ownerId: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const DASHBOARD = {
  id: "d1",
  organizationId: "org-1",
  name: "Board",
  visibility: "private",
  createdAt: AT,
  updatedAt: AT,
  panels: [],
};

const EXPORT = {
  id: "x1",
  organizationId: "org-1",
  format: "csv",
  status: "queued",
  createdAt: AT,
};

describe("reports write safety", () => {
  it("sends the updatedAt you read as expectedVersion", async () => {
    const t = transport({
      save_report: REPORT,
      save_report_dashboard: DASHBOARD,
    });

    const reports = createReports({ transport: t, tenant: "org-1" });

    const report = await reports
      .upsert({ name: "By status", definition: DEFINITION })
      .orThrow();

    await reports
      .upsert({
        id: "r1",
        name: "By status",
        definition: DEFINITION,
        expectedVersion: report.updatedAt,
      })
      .orThrow();
    await reports
      .upsertDashboard({
        id: "d1",
        name: "Board",
        panels: [],
        expectedVersion: report.updatedAt,
      })
      .orThrow();

    expect(t.calls[0]?.[1]).not.toHaveProperty("expected_version");
    expect(t.calls[1]?.[1]["expected_version"]).toBe(AT);
    expect(t.calls[2]?.[1]["expected_version"]).toBe(AT);
  });

  it("runs each create once per idempotencyKey", async () => {
    const t = transport({
      save_report: REPORT,
      save_report_dashboard: DASHBOARD,
      request_report_export: EXPORT,
    });

    const started = claims("started");

    const reports = createReports({
      transport: t,
      tenant: "org-1",
      idempotency: started,
    });

    await reports
      .upsert({ name: "A", definition: DEFINITION, idempotencyKey: "k1" })
      .orThrow();
    await reports
      .upsertDashboard({ name: "B", panels: [], idempotencyKey: "k2" })
      .orThrow();
    await reports
      .requestExport({ reportId: "r1", idempotencyKey: "k3" })
      .orThrow();

    expect(t.calls).toHaveLength(3);
    expect(started.log).toEqual(["complete", "complete", "complete"]);
  });

  it("returns the stored export on a replay without calling the database", async () => {
    const t = transport({});

    const reports = createReports({
      transport: t,
      tenant: "org-1",
      idempotency: claims("replay", EXPORT),
    });

    const queued = await reports
      .requestExport({ reportId: "r1", idempotencyKey: "k3" })
      .orThrow();

    expect(queued.id).toBe("x1");
    expect(t.calls).toHaveLength(0);
  });
});
