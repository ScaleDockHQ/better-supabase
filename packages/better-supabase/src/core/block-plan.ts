import type { BlockTransport } from "./block-transport.ts";
import type { DbError } from "./errors.ts";

import { encodeArguments } from "../ir/wire.ts";
import { dbError, dbErrorOf } from "./errors.ts";
import { isRecord } from "./guards.ts";
import { AsyncResult, err, ok } from "./result.ts";

/**
 * The SQL function call a block method makes, with its arguments in wire form:
 * what `planBlockCall` and `BlockSet.plan` return.
 */
export interface BlockCallPlan {
  /** The schema the block calls, such as `better_supabase`. */
  readonly schema: string;
  /** The function, such as `update_quote`. */
  readonly fn: string;
  /**
   * The named arguments as the transport sends them: dates as ISO text, money
   * as amount text, without the ones left `undefined`.
   */
  readonly args: Readonly<Record<string, unknown>>;
}

class PlannedCall extends Error {
  override readonly name = "PlannedCall";
}

function failureOf(settled: unknown): DbError | undefined {
  if (!isRecord(settled) || settled["ok"] !== false) {
    return undefined;
  }

  return dbErrorOf(settled["error"]);
}

/**
 * Runs one block method without calling the database and returns the first SQL
 * call it would make, built by the block's own argument code. An app function
 * can then call the block function with those arguments in the same transaction
 * as its own writes:
 *
 * ```ts
 * const plan = await planBlockCall(
 *   (transport) => createQuotes({ transport }),
 *   (quotes) => quotes.update({ quoteId, input }),
 * );
 * ```
 *
 * The method's own checks still run, so input it refuses comes back as its
 * error. A method that reads before it writes plans its first read, and one
 * that makes no call fails with `unsupported`.
 */
export function planBlockCall<C>(
  build: (transport: BlockTransport) => C,
  run: (client: C) => PromiseLike<unknown>,
): AsyncResult<BlockCallPlan> {
  return AsyncResult.from(async () => {
    let planned: BlockCallPlan | undefined;

    const transport: BlockTransport = {
      call(schema, fn, args) {
        planned ??= { schema, fn, args: encodeArguments(args) };

        return Promise.reject(new PlannedCall(`planned ${schema}.${fn}`));
      },
    };

    const settled = await run(build(transport));

    if (planned !== undefined) {
      return ok(planned);
    }

    return err(
      failureOf(settled) ??
        dbError("unsupported", "The block method made no SQL call to plan"),
    );
  });
}
