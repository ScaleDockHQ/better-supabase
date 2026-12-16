import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import type { PayrollRun } from "../../../src/blocks/payroll-export/index.ts";

import {
  afasPayrollFormat,
  createPayrollExport,
  loketPayrollFormat,
  nmbrsPayrollFormat,
  PayrollFormatError,
} from "../../../src/blocks/payroll-export/index.ts";
import { SPEC_PINS } from "../../../src/core/spec-pins.ts";
import { temporal } from "../../../src/core/temporal-required.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-11-01T08:00:00Z";

const { PlainDate, Instant } = temporal();

const RUN: PayrollRun = {
  id: "r1",
  organizationId: "org-1",
  periodFrom: PlainDate.from("2026-10-01"),
  periodTo: PlainDate.from("2026-10-31"),
  status: "draft",
  createdAt: Instant.from(AT),
  updatedAt: Instant.from(AT),
  lineCount: 4,
  lines: [
    {
      id: "l1",
      employeeId: "e1",
      employeeName: "Ada Lovelace",
      kind: "worked",
      paid: true,
      unit: "hours",
      quantity: 152.5,
      sourceCount: 19,
    },
    {
      id: "l2",
      employeeId: "e1",
      kind: "leave",
      code: "vacation",
      paid: true,
      unit: "days",
      quantity: 2,
      sourceCount: 1,
    },
    {
      id: "l3",
      employeeId: "e2",
      kind: "leave",
      code: "unpaid",
      paid: false,
      unit: "hours",
      quantity: 8,
      sourceCount: 1,
    },
    {
      id: "l4",
      employeeId: "e2",
      kind: "scheduled",
      paid: true,
      unit: "hours",
      quantity: 0.5,
      sourceCount: 1,
    },
  ],
};

const options = {
  employeeNumber: (line: { employeeId?: string }) =>
    ({ e1: "1001", e2: "1002" })[line.employeeId ?? ""],
  workedCode: "H2100",
  scheduledCode: "H2200",
  leaveCodes: { vacation: "V100", unpaid: "V900" },
};

const golden = (name: string): string =>
  readFileSync(new URL(`__golden__/${name}`, import.meta.url), "utf-8");

describe("nmbrsPayrollFormat", () => {
  it("writes the golden file", async () => {
    const file = await nmbrsPayrollFormat(options).render(RUN);

    expect(file.filename).toBe("nmbrs-2026-10-01-2026-10-31.csv");
    expect(file.contentType).toBe("text/csv");
    expect(file.body).toBe(golden("nmbrs.csv"));
  });

  it("names the pinned layout", () => {
    expect(nmbrsPayrollFormat(options).name).toBe(
      `nmbrs-variable-components@${SPEC_PINS.nmbrsImport}`,
    );
  });
});

describe("loketPayrollFormat", () => {
  it("writes the golden file", async () => {
    const file = await loketPayrollFormat(options).render(RUN);

    expect(file.filename).toBe("loket-2026-10-01-2026-10-31.csv");
    expect(file.body).toBe(golden("loket.csv"));
  });

  it("honours the delimiter and decimal options", async () => {
    const file = await loketPayrollFormat({
      ...options,
      delimiter: ",",
      decimal: ".",
    }).render(RUN);

    expect(file.body.split("\r\n")[1]).toBe(
      "1001,H2100,152.50,01-10-2026,31-10-2026,worked hours",
    );
  });
});

describe("afasPayrollFormat", () => {
  it("writes one row per line with year, period and dates", async () => {
    const file = await afasPayrollFormat(options).render(RUN);
    const rows = file.body.split("\r\n");

    expect(file.filename).toBe("afas-2026-10-01-2026-10-31.csv");
    expect(rows[0]).toBe(
      "Medewerker;Looncomponent;Waarde;Jaar;Periode;Begindatum;Einddatum;Toelichting",
    );
    expect(rows[1]).toBe(
      "1001;H2100;152,50;2026;10;01-10-2026;31-10-2026;worked hours",
    );
    expect(rows).toHaveLength(6);
    expect(afasPayrollFormat(options).name).toBe(
      `afas-variable-components@${SPEC_PINS.afasImport}`,
    );
  });

  it("honours the delimiter and decimal options", async () => {
    const file = await afasPayrollFormat({
      ...options,
      delimiter: ",",
      decimal: ".",
    }).render(RUN);

    expect(file.body.split("\r\n")[2]).toBe(
      "1001,V100,2.00,2026,10,01-10-2026,31-10-2026,leave vacation days",
    );
  });
});

describe("provider format failures", () => {
  it("throws for a person without a number and a leave type without a code", () => {
    expect(() =>
      nmbrsPayrollFormat({
        ...options,
        employeeNumber: () => undefined,
      }).render(RUN),
    ).toThrow(PayrollFormatError);
    expect(() =>
      loketPayrollFormat({ ...options, leaveCodes: {} }).render(RUN),
    ).toThrow(/no provider code/);
  });

  it("surfaces the failure from exportRun as an invalid_input error", async () => {
    const t = fieldsTransport({
      get_payroll_run: () => ({
        ...RUN,
        periodFrom: "2026-10-01",
        periodTo: "2026-10-31",
        createdAt: AT,
        updatedAt: AT,
        lines: RUN.lines,
      }),
    });

    const result = await createPayrollExport({
      transport: t,
      tenant: "org-1",
    }).exportRun({
      runId: "r1",
      format: loketPayrollFormat({ ...options, leaveCodes: {} }),
    });

    expect(result.ok).toBe(false);
    expect(!result.ok && result.error.kind).toBe("invalid_input");
  });
});
