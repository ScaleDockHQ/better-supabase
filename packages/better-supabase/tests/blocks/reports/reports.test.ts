import * as v from "valibot";
import { describe, expect, it } from "vitest";

import {
  REPORTS_EXPORT_QUEUE,
  createReports,
  defineReportEntity,
  measureKeys,
  pivotRun,
  reportRows,
  reportToCsv,
  reportsBlock,
  reportsEvents,
} from "../../../src/blocks/reports/index.ts";

const AT = "2026-10-22T10:00:00Z";

const DEFINITION = {
  entity: "invoice",
  rows: [{ field: "status" }],
  columns: [{ field: "customer" }],
  measures: [
    { agg: "count" as const },
    { agg: "sum" as const, field: "amount" },
  ],
};

const REPORT = {
  id: "r1",
  organizationId: "org-1",
  name: "By status",
  description: null,
  entity: "invoice",
  definition: DEFINITION,
  visibility: "tenant",
  ownerId: "u1",
  createdAt: AT,
  updatedAt: AT,
  fields: { cost_center: "ops" },
};

const RUN = {
  entity: "invoice",
  columns: [
    { key: "status", kind: "row", field: "status", label: "Status" },
    { key: "customer", kind: "column", field: "customer", label: "Customer" },
    { key: "count", kind: "measure", field: null, label: "Count" },
    { key: "amount_sum", kind: "measure", field: "amount", label: "Amount" },
    { key: "weird", kind: "other", field: null, label: "Weird" },
  ],
  cells: [
    {
      rows: ["paid"],
      columns: ["Acme"],
      values: { count: 2, amount_sum: 150, weird: true },
    },
    {
      rows: ["open"],
      columns: ["Bolt"],
      values: { count: 1, amount_sum: "25" },
    },
    { rows: [], columns: [] },
  ],
  totals: { count: 3, amount_sum: 175, x: false },
  rowCount: 3,
  truncated: false,
};

const PANEL = {
  id: "p1",
  position: 0,
  kind: "bar",
  title: "Panel",
  reportId: "r1",
  definition: null,
  options: { stacked: true },
  width: 6,
};

const DASHBOARD = {
  id: "d1",
  organizationId: "org-1",
  name: "Finance",
  description: "x",
  visibility: "private",
  ownerId: null,
  createdAt: AT,
  updatedAt: AT,
  panels: [
    PANEL,
    {
      ...PANEL,
      id: "p2",
      kind: "unknown",
      reportId: null,
      definition: DEFINITION,
      options: null,
    },
  ],
};

const EXPORT = {
  id: "e1",
  organizationId: "org-1",
  reportId: "r1",
  format: "csv",
  status: "queued",
  requestedBy: "u1",
  rowCount: null,
  filePath: null,
  error: null,
  createdAt: AT,
  finishedAt: null,
};

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        const found = results[fn];

        if (typeof found !== "function") {
          return Promise.resolve(found);
        }

        // SAFETY: a function result in the table is a `Handler`.
        return Promise.resolve((found as Handler)({ ...args }));
      },
    },
  };
}

const invoices = defineReportEntity({
  key: "invoice",
  table: "invoices",
  columns: { status: "text", customer: "text", amount: "number" },
});

describe("reports block", () => {
  it("describes itself", () => {
    expect(reportsBlock.name).toBe("reports");
    expect(reportsEvents).toBeDefined();
    expect(REPORTS_EXPORT_QUEUE).toBe("reports_export");
  });

  it("says why a run matched no row", async () => {
    const reasons = ["filtered", "no_rows", "other"];

    const fake = fakeTransport({
      run_report: () => ({ ...RUN, cells: [], empty: reasons.shift() }),
    });

    const reports = createReports({
      transport: fake.transport,
      tenant: "org-1",
    });

    const runs = [
      await reports.run({ definition: DEFINITION }).orThrow(),
      await reports.run({ definition: DEFINITION }).orThrow(),
      await reports.run({ definition: DEFINITION }).orThrow(),
    ];

    expect(runs.map((run) => run.empty)).toEqual([
      "filtered",
      "no_rows",
      undefined,
    ]);
  });

  it("runs, saves and reads reports", async () => {
    const fake = fakeTransport({
      report_entities: [
        {
          key: "invoice",
          label: null,
          permission: "x.read",
          columns: { status: "text" },
        },
        { key: "plain", columns: null },
      ],
      run_report: RUN,
      save_report: REPORT,
      get_report: (args: Record<string, unknown>) =>
        args["report_id"] === "none" ? null : REPORT,
      list_reports: [REPORT],
      delete_report: true,
      run_saved_report: RUN,
    });

    const reports = createReports({
      transport: fake.transport,
      tenant: "org-1",
      fields: v.object({ cost_center: v.optional(v.string()) }),
    });

    expect(await reports.entities().orThrow()).toEqual([
      {
        key: "invoice",
        label: undefined,
        permission: "x.read",
        columns: { status: "text" },
      },
      { key: "plain", label: undefined, permission: undefined, columns: {} },
    ]);

    const run = await reports
      .run({ definition: DEFINITION, filter: { type: "group", rules: [] } })
      .orThrow();

    expect(run.rowCount).toBe(3);
    expect(run.totals).toEqual({ count: 3, amount_sum: 175, x: null });
    expect(run.columns[4]?.kind).toBe("measure");
    expect(run.cells[0]?.values["weird"]).toBeNull();
    expect(run.cells[2]).toEqual({ rows: [], columns: [], values: {} });
    expect(run.empty).toBeUndefined();
    expect(fake.calls[1]).toEqual([
      "run_report",
      {
        tenant: "org-1",
        definition: DEFINITION,
        extra_filter: { type: "group", rules: [] },
      },
    ]);

    await reports.run({ definition: DEFINITION });

    expect(fake.calls[2]?.[1]["extra_filter"]).toBeNull();

    const saved = await reports
      .upsert({
        name: "By status",
        definition: DEFINITION,
        visibility: "tenant",
        fields: { cost_center: "ops" },
      })
      .orThrow();

    expect(saved.name).toBe("By status");
    expect(saved.description).toBeUndefined();
    expect(saved.fields).toEqual({ cost_center: "ops" });
    expect(fake.calls.at(-1)?.[1]["visibility"]).toBe("tenant");

    await reports.upsert({
      name: "n",
      definition: DEFINITION,
      id: "r1",
      description: "d",
    });

    expect(fake.calls.at(-1)?.[1]["report_id"]).toBe("r1");

    expect((await reports.get("r1").orThrow())?.id).toBe("r1");
    expect(await reports.get("none").orThrow()).toBeNull();
    expect(await reports.list({ entity: "invoice" }).orThrow()).toHaveLength(1);

    await reports.list();

    expect(fake.calls.at(-1)?.[1]["entity"]).toBeNull();
    expect(await reports.delete("r1").orThrow()).toBe(true);
    expect(
      (
        await reports
          .runSaved({ id: "r1", filter: { type: "group", rules: [] } })
          .orThrow()
      ).rowCount,
    ).toBe(3);

    await reports.runSaved({ id: "r1" });

    expect(fake.calls.at(-1)?.[1]["extra_filter"]).toBeNull();
  });

  it("fails on a stored definition without an entity", async () => {
    const reports = createReports({
      transport: fakeTransport({ get_report: { ...REPORT, definition: {} } })
        .transport,
      tenant: "org-1",
    });

    expect((await reports.get("r1")).ok).toBe(false);
  });

  it("refuses a call without a tenant", async () => {
    const reports = createReports({ transport: fakeTransport({}).transport });

    expect((await reports.run({ definition: DEFINITION })).ok).toBe(false);
  });

  it("checks definitions locally with entities and in the database without", async () => {
    const local = createReports({
      transport: fakeTransport({}).transport,
      entities: [invoices],
    });

    expect((await local.check(DEFINITION).orThrow()).ok).toBe(true);
    expect((await local.check({ entity: "x" }).orThrow()).ok).toBe(false);

    const fake = fakeTransport({
      check_report_definition: (args: Record<string, unknown>) =>
        args["definition"] === "bad"
          ? {
              ok: false,
              issues: [{ code: "REPORT_DEFINITION_INVALID", message: "nope" }],
            }
          : { ok: true },
    });

    const remote = createReports({ transport: fake.transport });

    expect(await remote.check(DEFINITION).orThrow()).toEqual({
      ok: true,
      definition: DEFINITION,
    });
    expect(await remote.check("bad").orThrow()).toEqual({
      ok: false,
      issues: [{ path: "", message: "nope" }],
    });
  });

  it("saves and runs dashboards", async () => {
    const fake = fakeTransport({
      save_report_dashboard: DASHBOARD,
      get_report_dashboard: (args: Record<string, unknown>) =>
        args["dashboard_id"] === "none" ? null : DASHBOARD,
      list_report_dashboards: [DASHBOARD],
      delete_report_dashboard: true,
      run_report_dashboard: {
        dashboard: { ...DASHBOARD, panels: undefined },
        panels: [
          { ...PANEL, result: RUN },
          {
            ...PANEL,
            id: "p2",
            error: { code: "REPORT_ENTITY_FORBIDDEN", message: "no" },
          },
        ],
      },
    });

    const reports = createReports({
      transport: fake.transport,
      tenant: "org-1",
    });

    const saved = await reports
      .upsertDashboard({
        name: "Finance",
        panels: [{ kind: "bar", reportId: "r1" }],
      })
      .orThrow();

    expect(saved.panels[0]?.kind).toBe("bar");
    expect(saved.panels[1]?.kind).toBe("table");
    expect(saved.panels[1]?.options).toEqual({});
    expect(saved.panels[1]?.definition?.entity).toBe("invoice");
    expect(saved.ownerId).toBeUndefined();

    await reports.upsertDashboard({
      name: "F",
      panels: [],
      id: "d1",
      description: "x",
      visibility: "tenant",
    });

    expect(fake.calls.at(-1)?.[1]["dashboard_id"]).toBe("d1");

    expect((await reports.getDashboard("d1").orThrow())?.id).toBe("d1");
    expect(await reports.getDashboard("none").orThrow()).toBeNull();
    expect(await reports.listDashboards().orThrow()).toHaveLength(1);
    expect(await reports.deleteDashboard("d1").orThrow()).toBe(true);

    const run = await reports
      .runDashboard({
        id: "d1",
        filters: { invoice: { type: "group", rules: [] } },
      })
      .orThrow();

    expect(run.dashboard.name).toBe("Finance");
    expect(run.panels[0]?.result?.rowCount).toBe(3);
    expect(run.panels[0]?.error).toBeUndefined();
    expect(run.panels[1]?.error).toEqual({
      code: "REPORT_ENTITY_FORBIDDEN",
      message: "no",
    });
    expect(run.panels[1]?.result).toBeUndefined();

    await reports.runDashboard({ id: "d1" });

    expect(fake.calls.at(-1)?.[1]["extra_filters"]).toBeNull();
  });

  it("requests exports and runs them as the requester", async () => {
    const stored: string[] = [];

    const fake = fakeTransport({
      request_report_export: EXPORT,
      get_report_export: (args: Record<string, unknown>) =>
        args["export_id"] === "none"
          ? null
          : { ...EXPORT, status: "failed", error: "boom" },
      run_report_export: (args: Record<string, unknown>) => {
        if (args["export_id"] === "e-done") {
          return { id: "e-done", status: "done" };
        }

        return {
          id: args["export_id"],
          format: args["export_id"] === "e-json" ? "json" : "csv",
          name: "By status",
          result: RUN,
        };
      },
      complete_report_export: {
        ...EXPORT,
        status: "done",
        rowCount: 3,
        filePath: "x.csv",
        finishedAt: AT,
      },
      fail_report_export: {
        ...EXPORT,
        status: "failed",
        error: "storing the file failed: disk",
      },
    });

    const reports = createReports({
      transport: fake.transport,
      tenant: "org-1",
    });

    const requested = await reports
      .requestExport({
        reportId: "r1",
        format: "json",
        definition: DEFINITION,
        filter: { type: "group", rules: [] },
      })
      .orThrow();

    expect(requested.status).toBe("queued");
    expect(requested.rowCount).toBeUndefined();

    await reports.requestExport({ definition: DEFINITION });

    expect(fake.calls.at(-1)?.[1]["format"]).toBe("csv");

    expect((await reports.getExport("e1").orThrow())?.error).toBe("boom");
    expect(await reports.getExport("none").orThrow()).toBeNull();

    const done = await reports
      .runExport({
        id: "e1",
        store: (file) => {
          stored.push(file.body, file.contentType, file.name);

          return Promise.resolve("exports/e1.csv");
        },
      })
      .orThrow();

    expect(done.status).toBe("done");
    expect(done.rowCount).toBe(3);
    expect(stored[0]).toContain("Status,Customer,Count,Amount");
    expect(stored.slice(1)).toEqual(["text/csv", "By status"]);

    await reports.runExport({
      id: "e-json",
      store: (file) => {
        stored.push(file.body, file.contentType);

        return Promise.resolve("exports/e-json.json");
      },
    });

    expect(stored.at(-1)).toBe("application/json");
    expect(JSON.parse(stored.at(-2) ?? "[]")).toHaveLength(3);

    const failed = await reports
      .runExport({ id: "e1", store: () => Promise.reject(new Error("disk")) })
      .orThrow();

    expect(failed.status).toBe("failed");
    expect(fake.calls.at(-1)?.[1]["message"]).toBe(
      "storing the file failed: disk",
    );

    await reports.runExport({ id: "e1", store: () => Promise.reject("plain") });

    expect(fake.calls.at(-1)?.[1]["message"]).toBe(
      "storing the file failed: plain",
    );

    expect(
      (
        await reports
          .runExport({ id: "e-done", store: () => Promise.resolve("x") })
          .orThrow()
      ).status,
    ).toBe("failed");
  });

  it("answers not found when a finished export is gone", async () => {
    const reports = createReports({
      transport: fakeTransport({
        run_report_export: { id: "e", status: "done" },
        get_report_export: null,
      }).transport,
      tenant: "org-1",
    });

    const result = await reports.runExport({
      id: "e",
      store: () => Promise.resolve("x"),
    });

    expect(result.ok).toBe(false);
  });

  it("serves the jobs queue", async () => {
    const fake = fakeTransport({
      run_report_export: { id: "e1", format: "csv", name: "n", result: RUN },
      complete_report_export: { ...EXPORT, status: "done" },
    });

    const reports = createReports({
      transport: fake.transport,
      tenant: "org-1",
    });

    const handler = reports.exportHandler(() => Promise.resolve("p.csv"));

    await handler({ exportId: "e1" });

    expect(fake.calls.map(([fn]) => fn)).toEqual([
      "run_report_export",
      "complete_report_export",
    ]);

    await expect(handler({})).rejects.toThrow("exportId");
    await expect(handler(null)).rejects.toThrow("exportId");

    const broken = createReports({
      transport: fakeTransport({ run_report_export: undefined }).transport,
      tenant: "org-1",
    }).exportHandler(() => Promise.resolve("p"));

    await expect(broken({ exportId: "e1" })).rejects.toThrow("undefined");
  });
});

describe("report helpers", () => {
  const run = {
    entity: "invoice",
    columns: [
      { key: "status", kind: "row" as const, label: "Status" },
      { key: "customer", kind: "column" as const, label: "Customer" },
      { key: "count", kind: "measure" as const, label: "Count" },
    ],
    cells: [
      { rows: ["paid"], columns: ["Acme"], values: { count: 2 } },
      { rows: [], columns: [], values: { count: 1 } },
    ],
    totals: { count: 3 },
    rowCount: 2,
    truncated: false,
  };

  it("flattens, exports and pivots a run", () => {
    expect(reportRows(run)).toEqual([
      { status: "paid", customer: "Acme", count: 2 },
      { status: null, customer: null, count: 1 },
    ]);
    expect(reportToCsv(run).split("\r\n")[0]).toBe("Status,Customer,Count");
    expect(pivotRun(run, [{ agg: "count" }]).rowKeys).toEqual([["paid"], []]);
    expect(measureKeys(DEFINITION)).toEqual(["count", "amount_sum"]);
  });
});
