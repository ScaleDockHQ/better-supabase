import type { BlockSqlContext } from "../context.ts";

import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";

/**
 * Moves the work orders on a merged registered subject to the record it merged
 * into.
 */
export function workOrderMerges(ctx: BlockSqlContext): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).map(
    (subject) =>
      [
        subject.type,
        { table: `${subject.schema}.${subject.table}`, extra: {} },
      ] as const,
  );

  return subjectMergeHandler(
    ctx,
    subjects,
    moveSubjectRows(
      {
        table: ctx.table("workOrders"),
        type: ctx.col("workOrders", "subjectType"),
        id: ctx.col("workOrders", "subjectId"),
      },
      "v_type",
    ),
  );
}
