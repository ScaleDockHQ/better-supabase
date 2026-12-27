import type { ThrowMapper } from "../core/result.ts";
import type { OperationRunner } from "../core/runner.ts";
import type { MutationOp } from "../ir/types.ts";
import type { SqlClient } from "../postgres/executor.ts";
import type { SchemaMeta, TableMeta } from "../schema/types.ts";
import type { Statement } from "./compile.ts";

import { getReachedTables } from "../core/define-lazy.ts";
import {
  DbException,
  dbError,
  mapDbError,
  withMaxAffected,
} from "../core/errors.ts";
import {
  AsyncResult,
  err,
  ok,
  toDbError,
  withErrorMapper,
} from "../core/result.ts";
import { invalidRequest } from "../ir/build.ts";
import { fromPgError } from "../postgres/pg-error.ts";

type Row = Record<string, unknown>;

/** What a role-bound query runs on. */
export interface Connection {
  readonly runner: OperationRunner;
  readonly client: SqlClient;
  /** The client is inside a transaction already, so a cursor needs no other. */
  readonly inTransaction: boolean;
  readonly register: (table: TableMeta) => void;
  readonly throwAs: ThrowMapper | undefined;
}

export interface RunOptions {
  /**
   * Checked before the statement starts, and between the batches of a stream. A
   * running statement is bounded by the role's `statement_timeout`.
   */
  readonly signal?: AbortSignal;
}

export interface StreamOptions extends RunOptions {
  /** Rows fetched per round trip. Defaults to 100. */
  readonly batchSize?: number;
}

const DEFAULT_BATCH_SIZE = 100;

/** Loads the tables a schema with lazy tables has not loaded yet. */
export async function ensureTables(
  connection: Connection,
  meta: SchemaMeta,
  sources: Iterable<{
    readonly table?: string;
    readonly options: Readonly<Record<string, unknown>>;
  }>,
): Promise<void> {
  if (meta.tableGetters === undefined) {
    return;
  }

  for (const { table, options } of sources) {
    if (table !== undefined) {
      await getReachedTables(
        meta,
        table,
        options["where"],
        connection.register,
      );
    }
  }
}

/** A driver error as a `DbError`, through the definition's mappers. */
function errorOf(connection: Connection, cause: unknown): DbException {
  if (cause instanceof DbException) {
    return cause;
  }

  const raw = fromPgError(cause);

  return new DbException(
    raw
      ? mapDbError(raw, connection.runner.runtime.errorMappers)
      : toDbError(cause),
  );
}

function checkSignal(signal: AbortSignal | undefined): void {
  if (signal?.aborted) {
    throw new DbException(dbError("aborted", "The request was aborted"));
  }
}

/** A `Result` that `throwAs` maps in `.orThrow()`, like a repository's. */
export function resultOf<T>(
  connection: Connection,
  run: () => Promise<T>,
  tableOf: () => TableMeta | undefined,
): AsyncResult<T> {
  const result = AsyncResult.from<T>(async () => {
    try {
      return ok(await run());
    } catch (cause) {
      const { error } = errorOf(connection, cause);
      const table = tableOf();

      return table ? connection.runner.fail<T>(table, error) : err(error);
    }
  });

  return connection.throwAs
    ? withErrorMapper(result, connection.throwAs)
    : result;
}

type Executed = {
  readonly rows: Row[];
  /** Rows the statement returned or, for a write without rows, wrote. */
  readonly count: number;
};

/** Runs a statement once and reports it as a `query` event. */
export async function execute(
  connection: Connection,
  statement: Statement,
  about: {
    readonly table: TableMeta | undefined;
    readonly operation: "select" | MutationOp["kind"];
    /** Whether rows come back under `row`; a raw statement's are plain. */
    readonly rows: "json" | "plain" | "count";
    readonly maxAffected?: number | undefined;
  },
  { signal }: RunOptions,
): Promise<Executed> {
  checkSignal(signal);

  const { events } = connection.runner.runtime;
  const started = performance.now();
  let executed: Executed | undefined;

  try {
    const found = await connection.client.queryRaw<Row>(statement.text, [
      ...statement.params,
    ]);

    if (about.rows === "count") {
      executed = { rows: [], count: Number(found[0]?.["count"] ?? 0) };
    } else {
      // SAFETY: the compiler returns each row as one json column, `row`.
      const read = (entry: Row): Row => entry["row"] as Row;

      const rows = statement.decode(
        about.rows === "json" ? found.map((entry) => read(entry)) : found,
      );

      executed = { rows, count: rows.length };
    }

    return executed;
  } catch (cause) {
    throw new DbException(
      withMaxAffected(errorOf(connection, cause).error, about.maxAffected),
    );
  } finally {
    if (about.table && events.has("query")) {
      events.emit("query", {
        table: about.table.key,
        operation: about.operation,
        ok: executed !== undefined,
        durationMs: performance.now() - started,
        rows: executed?.rows.length ?? 0,
        truncated: false,
      });
    }
  }
}

/**
 * A transaction held open until `end` is called, so a generator can use its
 * client between two `yield`s.
 */
async function heldTransaction(
  client: SqlClient,
): Promise<{
  readonly client: SqlClient;
  readonly end: (failure?: Error) => Promise<void>;
}> {
  if (!client.transaction) {
    throw new DbException(
      dbError("unsupported", "stream() needs a client with transactions"),
    );
  }

  const opened = Promise.withResolvers<SqlClient>();
  const ended = Promise.withResolvers<void>();

  const finished = client.transaction(async (scoped) => {
    opened.resolve(scoped);
    await ended.promise;
  });

  // A connection that can't be opened fails here, before the callback runs.
  finished.catch(opened.reject);

  return {
    client: await opened.promise,
    end: async (failure) => {
      if (failure) {
        ended.reject(failure);
      } else {
        ended.resolve();
      }

      await finished;
    },
  };
}

let cursors = 0;

/**
 * Reads a statement through a server-side cursor. Errors are thrown as
 * `DbException`s: a `for await` has no place for a `Result`.
 *
 * @yields {Row} Each decoded row
 */
export async function* streamRows(
  connection: Connection,
  prepare: () => Promise<Statement>,
  tableOf: () => TableMeta | undefined,
  { batchSize = DEFAULT_BATCH_SIZE, signal }: StreamOptions,
): AsyncGenerator<Row, void, undefined> {
  let held: Awaited<ReturnType<typeof heldTransaction>> | undefined;
  let failure: DbException | undefined;

  const fail = (cause: unknown): unknown => {
    failure = errorOf(connection, cause);
    const table = tableOf();

    const error = table
      ? (connection.runner.fail(table, failure.error).error ?? failure.error)
      : failure.error;

    return connection.throwAs
      ? connection.throwAs(error)
      : new DbException(error);
  };

  try {
    let client: SqlClient;
    let cursor: string;
    let statement: Statement;

    try {
      if (!Number.isSafeInteger(batchSize) || batchSize < 1) {
        invalidRequest("batchSize must be a whole number of at least 1");
      }

      checkSignal(signal);
      statement = await prepare();

      if (connection.inTransaction) {
        ({ client } = connection);
      } else {
        held = await heldTransaction(connection.client);
        ({ client } = held);
      }

      cursors += 1;
      cursor = `"bsb_stream_${String(cursors)}"`;

      await client.queryRaw(
        `declare ${cursor} no scroll cursor for ${statement.text}`,
        [...statement.params],
      );
    } catch (cause) {
      throw fail(cause);
    }

    try {
      for (;;) {
        let rows: Row[];

        try {
          checkSignal(signal);

          const found = await client.queryRaw<{ row: Row }>(
            `fetch forward ${String(batchSize)} from ${cursor}`,
          );

          rows = statement.decode(found.map((entry) => entry.row));
        } catch (cause) {
          throw fail(cause);
        }

        for (const row of rows) {
          if (signal?.aborted) {
            break;
          }

          yield row;
        }

        if (rows.length < batchSize && !signal?.aborted) {
          return;
        }
      }
    } finally {
      // Runs on the last row, an early `break` and a throw in the loop body. A
      // failed fetch has aborted the transaction, which closes the cursor.
      if (failure === undefined || failure.error.kind === "aborted") {
        await client.queryRaw(`close ${cursor}`).catch(() => undefined);
      }
    }
  } finally {
    // The rows are read; how the read-only transaction ends changes nothing.
    await held?.end(failure).catch(() => undefined);
  }
}

/** Set on a level of a transaction by the levels and statements inside it. */
interface Level {
  /** The statement error that aborted this level, if one did. */
  failure: { readonly cause: unknown } | undefined;
  /** A nested `$transaction` runs. */
  nested: boolean;
  closed: boolean;
}

/**
 * The client of one transaction level. It remembers a failed statement, because
 * Postgres answers `commit` in an aborted transaction with a silent rollback: a
 * callback that caught the error would otherwise report a success that wrote
 * nothing.
 */
function levelClient(client: SqlClient, level: Level): SqlClient {
  const check = (): void => {
    if (level.closed) {
      invalidRequest(
        "This transaction has ended. Await every statement inside its callback.",
      );
    }

    if (level.nested) {
      invalidRequest(
        "A nested transaction is open. Use the client its callback receives, and run nested transactions one after the other.",
      );
    }
  };

  return {
    queryRaw: async <R>(text: string, params?: unknown[]): Promise<R[]> => {
      check();

      try {
        return await client.queryRaw<R>(text, params);
      } catch (cause) {
        level.failure ??= { cause };
        throw cause;
      }
    },
    transaction: async <T>(
      fn: (scoped: SqlClient) => Promise<T>,
    ): Promise<T> => {
      check();

      if (!client.transaction) {
        invalidRequest("This connection can't open a nested transaction");
      }

      return client.transaction((scoped) => atLevel(scoped, (own) => fn(own)));
    },
  };
}

/** Runs `fn` on its own level and fails when a statement in it had failed. */
async function atLevel<T>(
  client: SqlClient,
  fn: (client: SqlClient, level: Level) => Promise<T>,
): Promise<T> {
  const level: Level = { failure: undefined, nested: false, closed: false };

  try {
    const value = await fn(levelClient(client, level), level);

    if (level.failure) {
      throw level.failure.cause;
    }

    return value;
  } finally {
    level.closed = true;
  }
}

/** A returned failed `Result`, on its way out of the transaction it rolls back. */
class ReturnedFailure extends DbException {}

interface ResultLike {
  readonly ok: boolean;
  readonly data: unknown;
  readonly error: unknown;
}

function isResult(value: unknown): value is ResultLike {
  return (
    typeof value === "object" &&
    value !== null &&
    "ok" in value &&
    typeof value.ok === "boolean" &&
    "data" in value &&
    "error" in value
  );
}

/**
 * The level a transaction client belongs to, to mark it while a nested one
 * runs.
 */
const levels = new WeakMap<SqlClient, Level>();

/**
 * Runs `fn` in one transaction, or in a savepoint when `connection` is in one.
 * A returned failed `Result` and a throw roll back.
 */
export function runTransaction(
  connection: Connection,
  fn: (client: SqlClient) => PromiseLike<unknown>,
): AsyncResult<unknown> {
  const outer = levels.get(connection.client);

  const result = AsyncResult.from<unknown>(async () => {
    const { client } = connection;
    let holds = false;

    try {
      if (!client.transaction) {
        throw new DbException(
          dbError("unsupported", "This client has no transactions"),
        );
      }

      const pending = client.transaction((scoped) =>
        atLevel(scoped, async (own, level) => {
          levels.set(own, level);
          const value = await fn(own);

          if (isResult(value)) {
            if (!value.ok) {
              throw new ReturnedFailure(toDbError(value.error));
            }

            return value.data;
          }

          return value;
        }),
      );

      // Set after the call above, which checks it: a second nested transaction
      // next to a running one is refused there and must not clear the mark.
      if (outer && !outer.nested) {
        outer.nested = true;
        holds = true;
      }

      return ok(await pending);
    } catch (cause) {
      if (!(cause instanceof DbException) && !fromPgError(cause)) {
        // The Result keeps the message; the stack goes to the log.
        connection.runner.runtime.events.logger.error(
          "a $transaction() threw",
          { cause },
        );
      }

      return err(errorOf(connection, cause).error);
    } finally {
      if (outer && holds) {
        outer.nested = false;
      }
    }
  });

  return connection.throwAs
    ? withErrorMapper(result, connection.throwAs)
    : result;
}
