import type { AsyncResult } from "../../core/result.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult as Async } from "../../core/result.ts";

/** The budget formats the import port is meant to read. */
export type BudgetImportFormat = "cuf" | "ibis";

/** One line of an imported budget, before it becomes a budget line. */
export interface ImportedBudgetLine {
  /** The line's code in the source file, when it has one. */
  readonly code?: string;
  readonly label: string;
  /** Hours; zero or more. */
  readonly hours?: number;
  /** Money in minor units of the budget's currency. */
  readonly amount?: bigint;
}

/** What a parser returns for one file. */
export interface ImportedBudget {
  readonly format: BudgetImportFormat;
  /** The project name in the source file. */
  readonly name?: string;
  /** An ISO 4217 code. */
  readonly currency: string;
  readonly lines: readonly ImportedBudgetLine[];
  /** Things the parser skipped or guessed, for a person to read. */
  readonly warnings: readonly string[];
}

/**
 * The port a budget file parser implements. The file formats (CUF and IBIS) are
 * defined by their owners and are not part of the library: an adapter package
 * supplies a parser for the version of the format it was built against, and the
 * block only consumes the parsed result. Parsers never throw for a bad file;
 * they return an error result.
 */
export interface BudgetParser {
  /** Bumped when the port changes shape. */
  readonly apiVersion?: 1;
  readonly format: BudgetImportFormat;
  /** Whether the parser recognizes the file, without reading all of it. */
  accepts(file: {
    readonly name: string;
    readonly content: Uint8Array;
  }): boolean;
  /** Reads a file. */
  parseBudget(file: {
    readonly name: string;
    readonly content: Uint8Array;
  }): AsyncResult<ImportedBudget>;
}

/**
 * The totals of an imported budget: the hours and the money its lines add up
 * to. A budget's lines are a breakdown, so a caller decides whether to save
 * these totals as the budget's own.
 */
export function importedBudgetTotals(budget: ImportedBudget): {
  readonly hours: number;
  readonly amount: bigint;
} {
  let hours = 0;
  let amount = 0n;

  for (const line of budget.lines) {
    hours += line.hours ?? 0;
    amount += line.amount ?? 0n;
  }

  return { hours, amount };
}

/**
 * Parses a file with the first parser that accepts it. A file no parser
 * recognizes is a `validation` error, not a throw.
 */
export function importBudget(input: {
  readonly parsers: readonly BudgetParser[];
  readonly file: { readonly name: string; readonly content: Uint8Array };
}): AsyncResult<ImportedBudget> {
  const parser = input.parsers.find((each) => each.accepts(input.file));

  if (parser === undefined) {
    return Async.err(
      dbError("invalid_input", `No budget parser accepts ${input.file.name}`, {
        hint: "BUDGET_FORMAT_UNKNOWN",
      }),
    );
  }

  return parser.parseBudget(input.file);
}
