import { describe, expect, it } from "vitest";

import {
  afasPayrollFormat,
  loketPayrollFormat,
  nmbrsPayrollFormat,
} from "../../src/blocks/payroll-export/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const options = { employeeNumber: () => "1", workedCode: "H", leaveCodes: {} };

describe("Nmbrs, Loket and AFAS payroll imports", () => {
  it("pins the assumed layouts", () => {
    expect(SPEC_PINS.nmbrsImport).toBe("variable-components-2026-12");
    expect(SPEC_PINS.loketImport).toBe("variable-data-2026-12");
    expect(SPEC_PINS.afasImport).toBe("variable-components-2026-12");
  });

  it("names each format after its pin", () => {
    expect(nmbrsPayrollFormat(options).name).toContain(SPEC_PINS.nmbrsImport);
    expect(loketPayrollFormat(options).name).toContain(SPEC_PINS.loketImport);
    expect(afasPayrollFormat(options).name).toContain(SPEC_PINS.afasImport);
  });
});
