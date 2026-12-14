import type { SlaPriorityMatrix } from "./sla.ts";

/**
 * The priority an impact and an urgency give in a priority matrix, or
 * `undefined` for a pair the matrix doesn't list. The `sla_priority_of`
 * function does the same in the database, over the policy that holds the
 * matrix.
 */
export function priorityFromMatrix(
  matrix: SlaPriorityMatrix,
  impact: string,
  urgency: string,
): string | undefined {
  const row = Object.hasOwn(matrix, impact) ? matrix[impact] : undefined;

  return row !== undefined && Object.hasOwn(row, urgency)
    ? row[urgency]
    : undefined;
}
