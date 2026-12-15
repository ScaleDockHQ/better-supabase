import type {
  BudgetImportFormat,
  BudgetParser,
  ImportedBudget,
} from "../blocks/project-budgets/budget-import.ts";
import type { Result } from "../core/result.ts";

import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";

/**
 * A `BudgetParser` for tests. It accepts files whose name ends in `.fake`,
 * reads their UTF-8 text as one line per budget line, `label;hours;amount` with
 * the amount in minor units, and takes the first line `name;currency`. It is
 * not a CUF or IBIS reader: those formats come from an adapter package.
 */
export function fakeBudgetParser(
  format: BudgetImportFormat = "cuf",
): BudgetParser {
  return {
    apiVersion: 1,
    format,
    accepts: (file) => file.name.endsWith(".fake"),
    parseBudget: (file) =>
      AsyncResult.from(() =>
        Promise.resolve(
          ((): Result<ImportedBudget> => {
            const rows = new TextDecoder()
              .decode(file.content)
              .split("\n")
              .map((row) => row.trim())
              .filter((row) => row !== "");

            const [head, ...rest] = rows;
            const [name, currency] = (head ?? "").split(";");

            if (name === undefined || currency?.length !== 3) {
              return err(
                dbError("invalid_input", "The first row is name;currency", {
                  hint: "BUDGET_FILE_INVALID",
                }),
              );
            }

            const warnings: string[] = [];

            const lines = rest.flatMap((row) => {
              const [label, hours, amount] = row.split(";");
              const parsedHours = Number(hours);

              if (
                label === undefined ||
                label === "" ||
                Number.isNaN(parsedHours)
              ) {
                warnings.push(`Skipped row: ${row}`);

                return [];
              }

              return [
                {
                  label,
                  hours: parsedHours,
                  ...(amount === undefined || amount === ""
                    ? {}
                    : { amount: BigInt(amount) }),
                },
              ];
            });

            const budget: ImportedBudget = {
              format,
              name,
              currency,
              lines,
              warnings,
            };

            return ok(budget);
          })(),
        ),
      ),
  };
}
