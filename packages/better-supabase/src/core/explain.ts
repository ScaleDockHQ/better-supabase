import type { Operation } from "../ir/types.ts";
import type { DbError } from "./errors.ts";
import type {
  ExecuteContext,
  ExecuteResult,
  Executor,
  ExplainOptions,
} from "./executor.ts";

import { dbError } from "./errors.ts";
import { AsyncResult, err, ok } from "./result.ts";

/** The plan for one request a callback sent. */
export interface ExplainedQuery {
  /** App key of the table. */
  readonly table: string;
  readonly kind: Operation["kind"];
  /**
   * The parsed `EXPLAIN (FORMAT JSON)` output, the text with `format: "text"`,
   * or `null` for a query that needs no request (an `in` list with no values).
   */
  readonly plan: unknown;
}

/** A `db`, or anything else with `$wrapExecutor`. */
interface Wrappable<D> {
  $wrapExecutor(wrap: (executor: Executor) => Executor): D;
}

const EMPTY: ExecuteResult = Object.freeze({ rows: [], count: 0 });

/**
 * The database's plan for every request `run` sends through `db`, in order. The
 * requests go through the db's plugins (tenant scoping, soft deletes, rules),
 * so each plan is the one the real call would get, but no rows are read or
 * written: the repository methods inside `run` see empty results, and their own
 * results are ignored.
 *
 * Over PostgREST this needs `db-plan-enabled`, which Supabase leaves off; turn
 * it on for development databases only. `analyze` runs the query, so it is
 * refused for writes.
 *
 * ```ts
 * const plans = await explainQueries(db, (db) =>
 *   db.customers.list({ where: { status: "active" } }),
 * ).orThrow();
 * ```
 */
export function explainQueries<D extends Wrappable<D>>(
  db: D,
  run: (db: D) => unknown,
  options: ExplainOptions = {},
): AsyncResult<readonly ExplainedQuery[]> {
  return AsyncResult.from(async () => {
    const plans: ExplainedQuery[] = [];
    let failure: DbError | undefined;

    const planning = (executor: Executor): Executor => ({
      name: executor.name,
      async execute(op: Operation, context: ExecuteContext) {
        if (failure) {
          return err(failure);
        }

        if (!executor.explain) {
          failure = dbError(
            "unsupported",
            `The ${executor.name} executor can't explain queries`,
          );

          return err(failure);
        }

        const plan = await executor.explain(op, context, options);

        if (!plan.ok) {
          failure = plan.error;

          return plan;
        }

        plans.push({ table: op.table.key, kind: op.kind, plan: plan.data });

        return ok(EMPTY);
      },
    });

    try {
      await run(db.$wrapExecutor(planning));
    } catch {
      // A method that throws on its empty result (`orThrow()`, a `get`
      // without a row) still sent its request; the plans are what count.
    }

    return failure ? err(failure) : ok(plans);
  });
}
