import type {
  BlockFunctionArgs,
  BlockFunctionName,
} from "../sql/block-function-args.generated.ts";
import type { StorageApi, StorageBucketApi } from "../storage/storage-api.ts";
import type { BlockTransport } from "./block-transport.ts";
import type { DbError } from "./errors.ts";

import { encodeArguments } from "../ir/wire.ts";
import { dbError, dbErrorOf } from "./errors.ts";
import { isRecord } from "./guards.ts";
import { AsyncResult, err, ok } from "./result.ts";

/**
 * The SQL function call a block method makes, with its arguments in wire form,
 * as `describeBlockCall` returns it.
 */
export interface BlockCallDescription<
  F extends BlockFunctionName = BlockFunctionName,
> {
  /** The schema the block calls, such as `better_supabase`. */
  readonly schema: string;
  /** The function, such as `update_quote`. */
  readonly fn: F;
  /**
   * The named arguments as a transport sends them: dates as ISO text, money as
   * amount text, without the ones left `undefined`. Typed from the function's
   * SQL signature.
   */
  readonly args: BlockFunctionArgs[F];
}

interface RecordedCall {
  readonly schema: string;
  readonly fn: string;
  readonly args: unknown;
}

/** What `describeBlockCall` passes to `build`. */
export interface DescribeBlockCallClientOptions {
  /** Records each call and rejects it, so nothing reaches the database. */
  readonly transport: BlockTransport;
  /** Refuses every Storage call, so nothing reaches Storage. */
  readonly storage: StorageApi;
}

/** Options for `describeBlockCall`. */
export interface DescribeBlockCallOptions<C, F extends BlockFunctionName> {
  /**
   * Builds the client with exactly these options, such as `(options) =>
   * blockSet.client(db, "quotes", options)`. Add no hooks or idempotency: they
   * would run for real.
   */
  readonly build: (options: DescribeBlockCallClientOptions) => C;
  /** The function the method must call, such as `update_quote`. */
  readonly fn: F;
  /** Calls one method of the client. */
  readonly run: (client: C) => PromiseLike<unknown>;
}

class DescribedCall extends Error {
  override readonly name = "DescribedCall";
}

const refused = (): never => {
  throw new DescribedCall("describeBlockCall refuses Storage calls");
};

function refusingStorage(): StorageApi {
  const bucket: StorageBucketApi = {
    upload: refused,
    update: refused,
    createSignedUploadUrl: refused,
    uploadToSignedUrl: refused,
    download: refused,
    info: refused,
    exists: refused,
    createSignedUrl: refused,
    createSignedUrls: refused,
    getPublicUrl: refused,
    remove: refused,
    copy: refused,
    move: refused,
    purgeCache: refused,
    list: refused,
    listV2: refused,
  };

  return { from: () => bucket, claimSignedUpload: refused };
}

function failureOf(settled: unknown): DbError | undefined {
  if (!isRecord(settled) || settled["ok"] !== false) {
    return undefined;
  }

  return dbErrorOf(settled["error"]);
}

function describes<F extends BlockFunctionName>(
  call: RecordedCall,
  fn: F,
): call is BlockCallDescription<F> {
  return call.fn === fn;
}

function unsupported(message: string): DbError {
  return dbError("unsupported", message);
}

/**
 * Runs one block method without calling the database and returns the SQL call
 * it makes, built by the block's own argument code. An app function can then
 * call the block function with those arguments in the same transaction as its
 * own writes:
 *
 * ```ts
 * const call = await describeBlockCall({
 *   build: (options) => blockSet.client(db, "quotes", options),
 *   fn: "update_quote",
 *   run: (quotes) => quotes.update({ quoteId, input }),
 * });
 * ```
 *
 * `fn` names a block function, and `args` is typed from that function's SQL
 * signature. Those names and signatures are public API under semver: a breaking
 * change to one ships in a major release.
 *
 * The method must make exactly one call, to `fn`; otherwise the result is an
 * `unsupported` error. Input the method refuses comes back as its error, and a
 * `run` that throws comes back as an `unexpected` error. The transport and
 * Storage are stubbed; other ports a block was given with `with`, such as an
 * HTTP provider, run as configured, so describe only methods that write through
 * SQL.
 */
export function describeBlockCall<C, F extends BlockFunctionName>(
  options: DescribeBlockCallOptions<C, F>,
): AsyncResult<BlockCallDescription<F>> {
  return AsyncResult.from(async () => {
    const calls: RecordedCall[] = [];

    const transport: BlockTransport = {
      call(schema, fn, args) {
        calls.push({ schema, fn, args: encodeArguments(args) });

        return Promise.reject(new DescribedCall(`described ${schema}.${fn}`));
      },
    };

    let settled: unknown;

    try {
      settled = await options.run(
        options.build({ transport, storage: refusingStorage() }),
      );
    } catch (cause) {
      return err(
        dbErrorOf(cause) ??
          dbError(
            "unexpected",
            cause instanceof Error ? cause.message : String(cause),
          ),
      );
    }

    const [first, ...rest] = calls;

    if (first === undefined) {
      return err(
        failureOf(settled) ??
          unsupported(`The block method made no call to ${options.fn}`),
      );
    }

    if (!describes(first, options.fn)) {
      return err(
        unsupported(
          `The block method calls ${first.fn} first, not ${options.fn}`,
        ),
      );
    }

    if (rest.length > 0) {
      return err(
        unsupported(
          `The block method makes ${String(calls.length)} calls, not one to ${options.fn}`,
        ),
      );
    }

    return ok(first);
  });
}
