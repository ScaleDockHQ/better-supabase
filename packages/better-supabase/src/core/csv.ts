export interface CsvOptions {
  /**
   * The columns in order. Defaults to every key of the rows, in the order they
   * first appear.
   */
  readonly columns?: readonly string[];
  /**
   * Prefixes a text cell that starts with `=`, `+`, `-`, `@`, a tab or a
   * carriage return with `'`, so a spreadsheet shows it instead of running it
   * as a formula (CSV injection). Default true.
   */
  readonly escapeFormulas?: boolean;
}

const FORMULA = /^[=+\-@\t\r]/;

function cell(value: unknown, escapeFormulas: boolean): string {
  if (value === null || value === undefined) {
    return "";
  }

  let text =
    typeof value === "string"
      ? value
      : typeof value === "number" ||
          typeof value === "boolean" ||
          typeof value === "bigint"
        ? String(value)
        : JSON.stringify(value);

  if (escapeFormulas && typeof value === "string" && FORMULA.test(text)) {
    text = `'${text}`;
  }

  return /[",\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
}

/** The columns of `rows`: every key, in the order it first appears. */
export function csvColumns(
  rows: readonly Readonly<Record<string, unknown>>[],
): string[] {
  const columns = new Set<string>();

  for (const row of rows) {
    for (const key of Object.keys(row)) {
      columns.add(key);
    }
  }

  return [...columns];
}

/** The header line of a CSV, with its CRLF. */
export function csvHeader(columns: readonly string[]): string {
  return `${columns.map((column) => cell(column, false)).join(",")}\r\n`;
}

/** The lines of `rows` in `columns`, each with its CRLF and no header. */
export function csvLines(
  rows: readonly Readonly<Record<string, unknown>>[],
  columns: readonly string[],
  escapeFormulas = true,
): string {
  return rows
    .map(
      (row) =>
        `${columns.map((column) => cell(row[column], escapeFormulas)).join(",")}\r\n`,
    )
    .join("");
}

/**
 * RFC 4180 CSV with a header row and CRLF line ends. Objects and arrays are
 * written as JSON, null and undefined as empty cells.
 */
export function toCsv(
  rows: readonly Readonly<Record<string, unknown>>[],
  options: CsvOptions = {},
): string {
  const columns = options.columns ?? csvColumns(rows);

  return (
    csvHeader(columns) + csvLines(rows, columns, options.escapeFormulas ?? true)
  );
}

/** Why `parseCsv` refused its input. */
export type CsvParseErrorCode =
  | "unterminated_quote"
  | "stray_quote"
  | "ragged_row";

/**
 * A CSV that does not parse, with the place it went wrong: `row` and `column`
 * count from 1, as a spreadsheet does, and `row` counts records, not lines.
 */
export class CsvParseError extends TypeError {
  readonly code: CsvParseErrorCode;
  readonly row: number;
  readonly column: number;

  constructor(
    code: CsvParseErrorCode,
    row: number,
    column: number,
    message: string,
  ) {
    super(`CSV row ${String(row)}, column ${String(column)}: ${message}`);
    this.name = "CsvParseError";
    this.code = code;
    this.row = row;
    this.column = column;
  }
}

/** What `parseCsv` takes. */
export interface ParseCsvOptions {
  /**
   * Refuses what RFC 4180 does not allow instead of reading it as text: a quote
   * inside an unquoted field or after a closing quote, and a row with another
   * number of fields than the first. Default false.
   */
  readonly strict?: boolean;
  /** One character between fields, such as `;` or a tab. Default `,`. */
  readonly delimiter?: string;
}

/**
 * Parses RFC 4180 CSV into rows of fields. A quoted field may contain the
 * delimiter, CRLF and `""` for one quote. A leading byte order mark is dropped,
 * and a trailing newline does not add a row. A quoted field that never closes
 * throws a `CsvParseError` with its row and column; with `strict`, so do stray
 * quotes and ragged rows.
 */
export function parseCsv(
  text: string,
  options: ParseCsvOptions = {},
): string[][] {
  const strict = options.strict ?? false;
  const delimiter = options.delimiter ?? ",";

  if (
    delimiter.length !== 1 ||
    delimiter === '"' ||
    delimiter === "\r" ||
    delimiter === "\n"
  ) {
    throw new TypeError(
      "parseCsv: delimiter is one character other than a quote or a line break",
    );
  }

  const input = text.startsWith("\uFEFF") ? text.slice(1) : text;
  const rows: string[][] = [];
  let row: string[] = [];
  let field = "";
  let quoted = false;
  // The field was quoted and its closing quote has been read.
  let closed = false;
  let quoteRow = 0;
  let quoteColumn = 0;
  let i = 0;

  const fail = (code: CsvParseErrorCode, message: string): never => {
    throw new CsvParseError(code, rows.length + 1, row.length + 1, message);
  };

  const pushField = (): void => {
    row.push(field);
    field = "";
    closed = false;
  };

  const pushRow = (): void => {
    pushField();

    const expected = rows[0]?.length;

    if (strict && expected !== undefined && row.length !== expected) {
      throw new CsvParseError(
        "ragged_row",
        rows.length + 1,
        Math.min(row.length, expected) + 1,
        `has ${String(row.length)} fields, the first row ${String(expected)}`,
      );
    }

    rows.push(row);
    row = [];
  };

  while (i < input.length) {
    const char = input[i] ?? "";

    if (quoted) {
      if (char === '"') {
        if (input[i + 1] === '"') {
          field += '"';
          i += 2;
          continue;
        }

        quoted = false;
        closed = true;
        i += 1;
        continue;
      }

      field += char;
      i += 1;
      continue;
    }

    if (char === delimiter) {
      pushField();
      i += 1;
      continue;
    }

    if (char === "\r" || char === "\n") {
      if (char === "\r" && input[i + 1] === "\n") {
        i += 1;
      }

      pushRow();
      i += 1;
      continue;
    }

    if (char === '"' && field === "" && !closed) {
      quoted = true;
      quoteRow = rows.length + 1;
      quoteColumn = row.length + 1;
      i += 1;
      continue;
    }

    if (strict && (char === '"' || closed)) {
      fail(
        "stray_quote",
        closed
          ? "has text after the closing quote of a quoted field"
          : "has a quote inside an unquoted field",
      );
    }

    field += char;
    i += 1;
  }

  if (quoted) {
    throw new CsvParseError(
      "unterminated_quote",
      quoteRow,
      quoteColumn,
      "a quoted field was not closed",
    );
  }

  if (field !== "" || row.length > 0 || closed) {
    pushRow();
  }

  return rows;
}
