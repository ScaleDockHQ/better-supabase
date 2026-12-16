import type { PayrollExportFormat } from "./format.ts";
import type { PayrollLine, PayrollRun } from "./payroll-export.ts";

import { SPEC_PINS } from "../../core/spec-pins.ts";
import { csvCell } from "./format.ts";

/** Thrown by a provider format when a run cannot be written as that file. */
export class PayrollFormatError extends Error {
  override readonly name = "PayrollFormatError";
}

/** The mapping every Dutch payroll file format needs from the app. */
export interface DutchPayrollFormatOptions {
  /**
   * The employee number the provider knows a line's person by. Payroll
   * providers key on their own number, which `employeeId` (a uuid) is not.
   * Return `undefined` for a person without one: the export then fails and
   * names the line.
   */
  readonly employeeNumber: (line: PayrollLine) => string | undefined;
  /** The provider's code for worked hours (`worked` lines). */
  readonly workedCode: string;
  /** The provider's code for scheduled shift hours; needed with `shifts`. */
  readonly scheduledCode?: string;
  /**
   * The provider's code per leave type key (`PayrollLine.code`), such as `{
   * vacation: "VERLOF" }`. A leave line whose type is missing fails the export,
   * so no leave goes unreported.
   */
  readonly leaveCodes: Readonly<Record<string, string>>;
  /** Default `;`. */
  readonly delimiter?: "," | ";" | "\t";
  /** The decimal separator of quantities. Nmbrs `.`, Loket `,`. */
  readonly decimal?: "." | ",";
}

interface Resolved {
  readonly code: string;
  readonly number: string;
  readonly quantity: string;
}

function resolve(
  line: PayrollLine,
  options: DutchPayrollFormatOptions,
  decimal: string,
): Resolved {
  const number = options.employeeNumber(line);

  if (number === undefined || number === "") {
    throw new PayrollFormatError(
      `payroll line ${line.id} has no employee number (${line.employeeName ?? line.employeeId ?? line.userId ?? "unknown person"})`,
    );
  }

  let code: string | undefined;

  if (line.kind === "worked") {
    code = options.workedCode;
  } else if (line.kind === "scheduled") {
    code = options.scheduledCode;
  } else {
    code = line.code === undefined ? undefined : options.leaveCodes[line.code];
  }

  if (code === undefined || code === "") {
    throw new PayrollFormatError(
      `payroll line ${line.id} (${line.kind}${line.code ? ` ${line.code}` : ""}) has no provider code`,
    );
  }

  return {
    code,
    number,
    quantity: line.quantity.toFixed(2).replace(".", decimal),
  };
}

function describe(line: PayrollLine): string {
  const what =
    line.kind === "leave"
      ? `leave ${line.code ?? ""}${line.paid ? "" : " (unpaid)"}`
      : line.kind;

  return `${what} ${line.unit}`.trim();
}

/** `10-10-2026`, the day-month-year layout Dutch imports read. */
function dutchDate(date: Temporal.PlainDate): string {
  const pad = (value: number): string => String(value).padStart(2, "0");

  return `${pad(date.day)}-${pad(date.month)}-${String(date.year)}`;
}

function csv(
  header: readonly string[],
  rows: readonly (readonly string[])[],
  delimiter: string,
): string {
  const write = (cells: readonly string[]): string =>
    cells.map((value) => csvCell(value, delimiter)).join(delimiter);

  return `${[write(header), ...rows.map(write)].join("\r\n")}\r\n`;
}

/**
 * Nmbrs: the variable wage components file import (company level, the "Wage
 * Components Var" tab of Import/Export). One row per payroll line:
 * `EmployeeNumber;ComponentCode;Value;Description;Year;Period`, where `Value`
 * is the hours or days of the line, and `Year` and `Period` (the month) come
 * from the end of the run's period.
 *
 * Assumption: Nmbrs documents the import as an Excel template and does not
 * publish a CSV column specification, so the column order and names are
 * unverified (`SPEC_PINS.nmbrsImport`). Check one run against the template your
 * account downloads, in the Nmbrs sandbox, before relying on it.
 */
export function nmbrsPayrollFormat(
  options: DutchPayrollFormatOptions,
): PayrollExportFormat {
  const delimiter = options.delimiter ?? ";";
  const decimal = options.decimal ?? ".";

  return {
    apiVersion: 1,
    name: `nmbrs-variable-components@${SPEC_PINS.nmbrsImport}`,
    render: (run: PayrollRun) => ({
      filename: `nmbrs-${run.periodFrom.toString()}-${run.periodTo.toString()}.csv`,
      contentType: "text/csv",
      body: csv(
        [
          "EmployeeNumber",
          "ComponentCode",
          "Value",
          "Description",
          "Year",
          "Period",
        ],
        run.lines.map((line) => {
          const found = resolve(line, options, decimal);

          return [
            found.number,
            found.code,
            found.quantity,
            describe(line),
            String(run.periodTo.year),
            String(run.periodTo.month),
          ];
        }),
        delimiter,
      ),
    }),
  };
}

/**
 * Loket.nl: the "variabele gegevens" import (Werkgever, Collectieve mutaties,
 * Importeren). One row per payroll line:
 * `Werknemernummer;Code;Aantal;Begindatum;Einddatum;Omschrijving`, with dates
 * as `dd-mm-yyyy` over the run's period and a decimal comma.
 *
 * Assumption: Loket asks you to download its own template and does not publish
 * the column layout publicly, so the columns are unverified
 * (`SPEC_PINS.loketImport`). Check one run against your template first.
 */
export function loketPayrollFormat(
  options: DutchPayrollFormatOptions,
): PayrollExportFormat {
  const delimiter = options.delimiter ?? ";";
  const decimal = options.decimal ?? ",";

  return {
    apiVersion: 1,
    name: `loket-variable-data@${SPEC_PINS.loketImport}`,
    render: (run: PayrollRun) => ({
      filename: `loket-${run.periodFrom.toString()}-${run.periodTo.toString()}.csv`,
      contentType: "text/csv",
      body: csv(
        [
          "Werknemernummer",
          "Code",
          "Aantal",
          "Begindatum",
          "Einddatum",
          "Omschrijving",
        ],
        run.lines.map((line) => {
          const found = resolve(line, options, decimal);

          return [
            found.number,
            found.code,
            found.quantity,
            dutchDate(run.periodFrom),
            dutchDate(run.periodTo),
            describe(line),
          ];
        }),
        delimiter,
      ),
    }),
  };
}

/**
 * AFAS Profit: the variable wage components import ("Looncomponenten
 * (variabel)", Profit Loonadministratie, Importeren). One row per payroll line:
 * `Medewerker;Looncomponent;Waarde;Jaar;Periode;Begindatum;Einddatum;Toelichting`,
 * with dates as `dd-mm-yyyy`, a decimal comma, and `Jaar` and `Periode` (the
 * month) from the end of the run's period.
 *
 * Assumption: AFAS builds the import from an import definition that each
 * administration configures, so the columns are unverified
 * (`SPEC_PINS.afasImport`). Match the definition to these columns, or check one
 * run against your own definition first.
 */
export function afasPayrollFormat(
  options: DutchPayrollFormatOptions,
): PayrollExportFormat {
  const delimiter = options.delimiter ?? ";";
  const decimal = options.decimal ?? ",";

  return {
    apiVersion: 1,
    name: `afas-variable-components@${SPEC_PINS.afasImport}`,
    render: (run: PayrollRun) => ({
      filename: `afas-${run.periodFrom.toString()}-${run.periodTo.toString()}.csv`,
      contentType: "text/csv",
      body: csv(
        [
          "Medewerker",
          "Looncomponent",
          "Waarde",
          "Jaar",
          "Periode",
          "Begindatum",
          "Einddatum",
          "Toelichting",
        ],
        run.lines.map((line) => {
          const found = resolve(line, options, decimal);

          return [
            found.number,
            found.code,
            found.quantity,
            String(run.periodTo.year),
            String(run.periodTo.month),
            dutchDate(run.periodFrom),
            dutchDate(run.periodTo),
            describe(line),
          ];
        }),
        delimiter,
      ),
    }),
  };
}
