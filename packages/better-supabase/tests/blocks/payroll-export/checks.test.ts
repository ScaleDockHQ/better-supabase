import { describe, expect, it } from "vitest";

import type {
  PayrollLine,
  PayrollRun,
} from "../../../src/blocks/payroll-export/index.ts";

import { openItemsOf } from "../../../src/blocks/payroll-export/checks.ts";
import {
  comparePayrollRuns,
  createPayrollExport,
  previousExportedRun,
} from "../../../src/blocks/payroll-export/index.ts";
import { temporal } from "../../../src/core/temporal-required.ts";
import { fieldsTransport } from "../fields-transport.ts";

const { PlainDate, Instant } = temporal();
const AT = "2026-11-01T08:00:00Z";

const line = (
  id: string,
  employeeId: string,
  quantity: number,
  extra: Partial<PayrollLine> = {},
): PayrollLine => ({
  id,
  employeeId,
  kind: "worked",
  paid: true,
  unit: "hours",
  quantity,
  sourceCount: 1,
  ...extra,
});

const run = (
  id: string,
  from: string,
  to: string,
  lines: readonly PayrollLine[],
  status: PayrollRun["status"] = "draft",
): PayrollRun => ({
  id,
  organizationId: "org-1",
  periodFrom: PlainDate.from(from),
  periodTo: PlainDate.from(to),
  status,
  createdAt: Instant.from(AT),
  updatedAt: Instant.from(AT),
  lineCount: lines.length,
  lines,
});

const OCTOBER = run(
  "oct",
  "2026-10-01",
  "2026-10-31",
  [
    line("a", "e1", 160),
    line("b", "e2", 80),
    line("c", "e3", 40),
    line("d", "e1", 2, { kind: "leave", code: "vacation", unit: "days" }),
  ],
  "exported",
);

const NOVEMBER = run("nov", "2026-11-01", "2026-11-30", [
  line("a2", "e1", 100),
  line("a3", "e1", 60),
  line("b2", "e2", 120, { employeeName: "Grace Hopper" }),
  line("c2", "e3", 40.5),
  line("e2", "e4", 24),
]);

describe("comparePayrollRuns", () => {
  it("flags moves past the threshold, new and missing lines", () => {
    const found = comparePayrollRuns(NOVEMBER, OCTOBER);

    expect(found).toEqual([
      {
        person: "e2",
        employeeName: "Grace Hopper",
        kind: "worked",
        unit: "hours",
        previous: 80,
        current: 120,
        change: 40,
        share: 0.5,
        reason: "changed",
      },
      {
        person: "e4",
        kind: "worked",
        unit: "hours",
        previous: 0,
        current: 24,
        change: 24,
        reason: "new",
      },
      {
        person: "e1",
        kind: "leave",
        code: "vacation",
        unit: "days",
        previous: 2,
        current: 0,
        change: -2,
        share: -1,
        reason: "missing",
      },
    ]);
  });

  it("honours the threshold and the minimum change", () => {
    expect(
      comparePayrollRuns(NOVEMBER, OCTOBER, { threshold: 0.6 }).map(
        (deviation) => deviation.person,
      ),
    ).toEqual(["e4", "e1"]);
    expect(
      comparePayrollRuns(NOVEMBER, OCTOBER, { minimumChange: 30 }).map(
        (deviation) => deviation.person,
      ),
    ).toEqual(["e2"]);
  });
});

describe("previousExportedRun", () => {
  it("picks the exported run that ends last before the period", () => {
    const older = run("sep", "2026-09-01", "2026-09-30", [], "exported");
    const draft = run("oct-draft", "2026-10-01", "2026-10-31", []);

    expect(
      previousExportedRun(NOVEMBER, [older, OCTOBER, draft, NOVEMBER])?.id,
    ).toBe("oct");
    expect(previousExportedRun(OCTOBER, [OCTOBER, draft])).toBeUndefined();
  });
});

describe("openItemsOf", () => {
  it("reads the input check and refuses an unknown source", () => {
    expect(
      openItemsOf(
        [
          { source: "pending_leave", userId: "u1", employeeId: null, count: 2 },
          { source: "running_time", employeeId: "e1", count: "1" },
        ],
        "check_payroll_run_input",
      ),
    ).toEqual([
      { source: "pending_leave", userId: "u1", count: 2 },
      { source: "running_time", employeeId: "e1", count: 1 },
    ]);
    expect(() =>
      openItemsOf([{ source: "late", count: 1 }], "check_payroll_run_input"),
    ).toThrow('unknown payroll open item source "late"');
  });
});

const json = (value: PayrollRun): Record<string, unknown> => ({
  ...value,
  periodFrom: value.periodFrom.toString(),
  periodTo: value.periodTo.toString(),
  createdAt: AT,
  updatedAt: AT,
  lines: value.lines.map((entry) => ({
    ...entry,
    quantity: String(entry.quantity),
  })),
});

describe("payroll checks on the client", () => {
  it("calls the input check", async () => {
    const transport = fieldsTransport({
      check_payroll_run_input: () => [
        { source: "unapproved_time", userId: "u1", count: 3 },
      ],
    });

    const client = createPayrollExport({ tenant: "org-1", transport });
    const result = await client.checkInput("nov");

    expect(result.ok && result.data).toEqual([
      { source: "unapproved_time", userId: "u1", count: 3 },
    ]);
    expect(transport.calls).toEqual([
      ["check_payroll_run_input", { run_id: "nov" }],
    ]);
  });

  it("compares a run with the last exported run", async () => {
    const client = createPayrollExport({
      tenant: "org-1",
      transport: fieldsTransport({
        list_payroll_runs: () => [json(OCTOBER), json(NOVEMBER)],
        get_payroll_run: (args) =>
          args["run_id"] === "oct" ? json(OCTOBER) : json(NOVEMBER),
      }),
    });

    const result = await client.checkOutput({ runId: "nov", threshold: 0.6 });

    expect(result.ok).toBe(true);
    expect(result.ok && result.data.previous?.id).toBe("oct");
    expect(result.ok && result.data.deviations.map((d) => d.person)).toEqual([
      "e4",
      "e1",
    ]);
  });

  it("returns no deviations without an earlier export", async () => {
    const client = createPayrollExport({
      tenant: "org-1",
      transport: fieldsTransport({
        list_payroll_runs: () => [json(NOVEMBER)],
        get_payroll_run: () => json(NOVEMBER),
      }),
    });

    const result = await client.checkOutput({ runId: "nov" });

    expect(result.ok && result.data).toEqual({ deviations: [] });
  });

  it("fails for an unknown run and passes a failed list on", async () => {
    const unknown = createPayrollExport({
      tenant: "org-1",
      transport: fieldsTransport({ get_payroll_run: () => null }),
    });

    const missing = await unknown.checkOutput({ runId: "nov" });

    expect(missing.ok).toBe(false);

    const broken = createPayrollExport({
      tenant: "org-1",
      transport: fieldsTransport({ get_payroll_run: () => json(NOVEMBER) }),
    });

    const failed = await broken.checkOutput({ runId: "nov" });

    expect(failed.ok).toBe(false);
  });
});
