import type { Pool } from "pg";

import type { SupabaseWorldOptions, WorldConnection } from "./types.ts";

import { isRecord } from "../../core/guards.ts";
import { usesTransactionPooler } from "../../postgres/pooler.ts";

/**
 * Whether a caller's pool reaches a transaction pooler, read from the options
 * `pg.Pool` keeps: its connection string, else its port (6543). `undefined`
 * when the options name neither, as for a pool configured through the `PG*`
 * variables.
 */
function poolUsesTransactionPooler(pool: Pool): boolean | undefined {
  // A pool that is not a `pg.Pool` may carry no options at all.
  const options: unknown = pool.options;

  if (!isRecord(options)) {
    return undefined;
  }

  const { connectionString, port } = options;

  if (typeof connectionString === "string") {
    return usesTransactionPooler(connectionString);
  }

  return typeof port === "number" ? port === 6543 : undefined;
}

/**
 * The World's connection mode and whether its pool reaches a transaction
 * pooler. The World's own pool is read from `connectionString`; a caller's pool
 * from its options, because the environment's URL says nothing about it. Throws
 * a `TypeError` for a caller's pool that shows neither a connection string nor
 * a port when `connection` is unset.
 */
export function worldConnection(
  options: Pick<SupabaseWorldOptions, "connection" | "pool">,
  connectionString: string | undefined,
): { readonly connection: WorldConnection; readonly pooled: boolean } {
  const pooled =
    options.pool === undefined
      ? usesTransactionPooler(connectionString)
      : poolUsesTransactionPooler(options.pool);

  if (options.connection !== undefined) {
    return { connection: options.connection, pooled: pooled === true };
  }

  if (pooled === undefined) {
    throw new TypeError(
      'better-supabase: createSupabaseWorld cannot tell whether `pool` reaches a transaction pooler, because its options name no connection string and no port; pass `connection` ("session" or "transaction")',
    );
  }

  return { connection: pooled ? "transaction" : "session", pooled };
}
