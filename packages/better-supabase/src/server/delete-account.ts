import type { SupabaseClient } from "@supabase/supabase-js";

import type { BetterSupabase } from "../core/define.ts";
import type { DbError } from "../core/errors.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { SqlClient } from "../postgres/executor.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { AnyBucket } from "../storage/index.ts";

import { authErrorKind } from "../auth/error-kind.ts";
import { dbError, isDbError, mapDbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { fromPgError } from "../postgres/pg-error.ts";

export interface DeleteAccountOptions {
  /**
   * Buckets to clear first. Objects whose `owner` placeholder (`{userId}`, or
   * `owner.param` for `owner` buckets) is the user are removed; buckets without
   * one are skipped.
   */
  readonly buckets?: readonly AnyBucket[];
  /**
   * App keys of tables whose rows the database deletes or updates with the user
   * (`on delete cascade` or `set null` to `auth.users`). They get a table-wide
   * `mutation` notice, so caches drop their reads.
   */
  readonly cascades?: readonly string[];
  readonly context?: RequestContext;
  readonly signal?: AbortSignal;
  /**
   * Direct Postgres with rights on `auth.users` (`postgres.admin`). When the
   * Auth server reports a database error, the delete is replayed in a statement
   * that is rolled back, and the database's own error (its SQLSTATE and hint,
   * such as `ORGANIZATION_OWNER_REQUIRED`) is returned instead of Auth's
   * generic one. `server.deleteAccount` passes its `postgres.admin`.
   */
  readonly sql?: SqlClient;
}

export interface DeleteAccountResult {
  readonly userId: string;
  /** Removed objects per bucket id. */
  readonly removed: Readonly<Record<string, number>>;
}

const REMOVE_BATCH = 1000;

interface AuthLinkError {
  readonly message?: string;
  readonly name?: string;
  readonly status?: number;
  readonly code?: string;
}

/** Maps an `AuthApiError` from `auth.admin.deleteUser` to a `DbError`. */
export function fromAuthError(raw: unknown): DbError {
  if (isDbError(raw)) {
    return raw;
  }

  // SAFETY: every AuthLinkError field is optional and read with a fallback, so
  // any object fits.
  const failure = (
    typeof raw === "object" && raw !== null ? raw : {}
  ) as AuthLinkError;

  const message = failure.message ?? "Auth request failed";

  const base = {
    table: "auth.users",
    ...(failure.code ? { code: failure.code } : {}),
  };

  if (failure.code === "user_not_found" || failure.status === 404) {
    return dbError("not_found", message, base);
  }

  // Workaround for supabase/auth#2972: Auth reports a refused delete only as
  // `unexpected_failure`, so the message is matched; use its code once it has one.
  if (/database error deleting user/i.test(message)) {
    return dbError("conflict", message, {
      ...base,
      hint: "A foreign key to auth.users without on delete cascade or set null blocks the delete (doctor BS406)",
    });
  }

  if (failure.status === 401) {
    return dbError("unauthorized", message, base);
  }

  if (failure.status === 403) {
    return dbError("forbidden", message, base);
  }

  if (authErrorKind(raw) === "rate-limited") {
    return dbError("rate_limited", message, base);
  }

  return authErrorKind(raw) === "retryable"
    ? dbError("network", message, base)
    : dbError("unexpected", message, base);
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PROBE = "better_supabase.delete_account_probe";

/**
 * The database error that refuses deleting `userId`, from the delete and its
 * deferred checks run in a `do` block that always fails, so nothing is deleted.
 * Undefined when the delete itself would pass.
 */
async function databaseRefusal(
  sql: SqlClient,
  userId: string,
): Promise<DbError | undefined> {
  if (!UUID.test(userId)) {
    return undefined;
  }

  try {
    await sql.queryRaw(`do $$
begin
  delete from auth.users where id = '${userId}';
  set constraints all immediate;
  raise exception '${PROBE}';
end;
$$`);
  } catch (cause) {
    // postgres.admin throws a DbError; a plain pg client its own error.
    const raw = isDbError(cause) ? undefined : fromPgError(cause);
    const error = isDbError(cause) ? cause : raw && mapDbError(raw);

    if (!error || error.message === PROBE) {
      return undefined;
    }

    return { ...error, table: "auth.users" };
  }

  return undefined;
}

/**
 * Deletes the Auth user, then removes their Storage objects, then announces the
 * delete. Rows referencing `auth.users` follow their foreign keys. The objects
 * are listed first and removed only once the user is gone, so a delete the
 * database refuses leaves them in place.
 *
 * `server.deleteAccount` calls it with the server's service client. Apps on the
 * `@supabase/server` pipeline call it with theirs:
 * `deleteAccount(betterSupabase, ctx.supabaseAdmin, userId)`.
 */
export function deleteAccount<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C,
>(
  betterSupabase: Pick<BetterSupabase<M, D, F, E, C>, "events">,
  service: SupabaseClient | (() => SupabaseClient),
  userId: string,
  options: DeleteAccountOptions = {},
): AsyncResult<DeleteAccountResult> {
  return AsyncResult.from(async () => {
    const client = typeof service === "function" ? service() : service;
    const listedPaths: [AnyBucket, string[]][] = [];

    for (const bucket of options.buckets ?? []) {
      const param = bucket.owner;

      if (!param) {
        continue;
      }

      options.signal?.throwIfAborted();
      // A user's objects can sit under every tenant they belonged to.
      const storage = bucket.connect(client, { allTenants: true });

      // The service client may walk from the bucket root when the owner is
      // not the first path segment.
      const listed = await storage.list(
        { [param]: userId },
        { root: true, ...(options.signal ? { signal: options.signal } : {}) },
      );

      if (!listed.ok) {
        return listed;
      }

      listedPaths.push([
        bucket,
        listed.data
          .map((object) => object.path)
          .filter((path) => {
            // SAFETY: the bucket's path template returns its named parameters, or
            // null when the path does not match.
            const values = bucket.match(path) as Record<string, unknown> | null;

            return values?.[param] === userId;
          }),
      ]);
    }

    options.signal?.throwIfAborted();
    // A retry after the Auth user was deleted still clears their objects, and
    // doesn't announce the delete a second time.
    let alreadyGone = false;

    try {
      const { error } = await client.auth.admin.deleteUser(userId);
      const failure = error ? fromAuthError(error) : undefined;

      if (failure?.kind === "not_found") {
        alreadyGone = true;
      } else if (failure) {
        // GoTrue reports a refused delete as "Database error deleting user",
        // or only as an unexpected failure (500).
        const refusal =
          options.sql &&
          (failure.kind === "conflict" ||
            failure.kind === "network" ||
            failure.kind === "unexpected")
            ? await databaseRefusal(options.sql, userId)
            : undefined;

        return err(refusal ?? failure);
      }
    } catch (cause) {
      return err(fromAuthError(cause));
    }

    const removed: Record<string, number> = {};

    for (const [bucket, paths] of listedPaths) {
      const storage = bucket.connect(client, { allTenants: true });

      for (let start = 0; start < paths.length; start += REMOVE_BATCH) {
        const batch = await storage.remove(
          paths.slice(start, start + REMOVE_BATCH),
        );

        if (!batch.ok) {
          return batch;
        }
      }

      removed[bucket.id] = paths.length;
    }

    if (alreadyGone) {
      return ok({ userId, removed });
    }

    const context = options.context ?? {};
    betterSupabase.events.emit("mutation", {
      table: "auth.users",
      kind: "delete",
      rows: [{ id: userId }],
      context,
    });

    for (const table of options.cascades ?? []) {
      betterSupabase.events.emit("mutation", {
        table,
        kind: "delete",
        rows: [],
        context,
      });
    }

    return ok({ userId, removed });
  });
}
