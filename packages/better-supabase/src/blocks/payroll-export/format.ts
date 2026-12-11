import type { PayrollLine, PayrollRun } from "./payroll-export.ts";

import { portOf } from "../../core/block-helpers.ts";

/** A rendered export: what to save or send to the payroll provider. */
export interface PayrollExportFile {
  /** A file name without a path, such as `payroll-2026-10.csv`. */
  readonly filename: string;
  /** The media type, such as `text/csv`. */
  readonly contentType: string;
  readonly body: string;
}

/**
 * Renders the lines of a run in the file layout of one payroll provider.
 * Versioned: a breaking change ships a new `apiVersion`. `better-supabase`
 * bundles a CSV reference format; a provider package implements the layout of
 * its own import file, and `exportRun` calls it, hashes the file and locks the
 * run.
 */
export interface PayrollExportFormat {
  readonly apiVersion: 1;
  /** The format's name, such as `loonzaken-csv`; kept on the run. */
  readonly name: string;
  render(run: PayrollRun): PayrollExportFile | Promise<PayrollExportFile>;
}

/** Checks the format's `apiVersion` before rendering with it. */
export function payrollFormatOf(
  format: PayrollExportFormat,
): PayrollExportFormat {
  portOf(
    `payroll export format "${format.name}"`,
    "payroll export format",
    format,
  );

  return format;
}

export interface CsvPayrollFormatOptions {
  /** Default `;`, which spreadsheets in most European locales open directly. */
  readonly delimiter?: "," | ";" | "\t";
  /** The decimal separator of quantities. Default `.`. */
  readonly decimal?: "." | ",";
  /** The name the format keeps on the run. Default `csv`. */
  readonly name?: string;
}

const COLUMNS = [
  "employee_id",
  "user_id",
  "employee_name",
  "kind",
  "code",
  "paid",
  "unit",
  "quantity",
] as const;

/**
 * The characters a spreadsheet reads as the start of a formula, per the OWASP
 * CSV injection guidance: `=`, `+`, `-`, `@`, tab and carriage return.
 */
const FORMULA_START = /^[=+\-@\t\r]/u;

/** A plain number, such as `-1.50` or `-1,50`, which no sheet runs. */
const PLAIN_NUMBER = /^-?\d+(?:[.,]\d+)?$/u;

/**
 * One CSV cell: a value that starts with a formula character gets a leading `'`
 * so a spreadsheet shows it as text, and the cell is quoted when it needs it. A
 * plain number, such as a negative quantity, stays a number.
 */
export function csvCell(value: string, delimiter: string): string {
  const safe =
    FORMULA_START.test(value) && !PLAIN_NUMBER.test(value)
      ? `'${value}`
      : value;

  return /["\r\n]/.test(safe) || safe.includes(delimiter)
    ? `"${safe.replaceAll('"', '""')}"`
    : safe;
}

function row(
  line: PayrollLine,
  options: Required<CsvPayrollFormatOptions>,
): string {
  const quantity = line.quantity.toFixed(2).replace(".", options.decimal);

  return [
    line.employeeId ?? "",
    line.userId ?? "",
    line.employeeName ?? "",
    line.kind,
    line.code ?? "",
    line.paid ? "yes" : "no",
    line.unit,
    quantity,
  ]
    .map((value) => csvCell(value, options.delimiter))
    .join(options.delimiter);
}

/**
 * The reference `PayrollExportFormat`: one CSV row per line with the employee,
 * kind, leave code, unit and quantity, and a header. Provider formats follow
 * the same shape.
 */
export function csvPayrollFormat(
  options: CsvPayrollFormatOptions = {},
): PayrollExportFormat {
  const resolved: Required<CsvPayrollFormatOptions> = {
    delimiter: options.delimiter ?? ";",
    decimal: options.decimal ?? ".",
    name: options.name ?? "csv",
  };

  return {
    apiVersion: 1,
    name: resolved.name,
    render: (run) => ({
      filename: `payroll-${run.periodFrom.toString()}-${run.periodTo.toString()}.csv`,
      contentType: "text/csv",
      body: `${[COLUMNS.join(resolved.delimiter), ...run.lines.map((line) => row(line, resolved))].join("\r\n")}\r\n`,
    }),
  };
}
