import type { DbError } from "../core/errors.ts";
import type { AsyncResult, Result } from "../core/result.ts";
import type {
  StorageBucketApi,
  StorageObjectInfo,
  StorageResponse,
} from "./storage-api.ts";

import { err, ok } from "../core/result.ts";
import { OCTET_STREAM } from "./transfer.ts";

type Run = <T>(
  fn: () => PromiseLike<StorageResponse<T>>,
) => AsyncResult<NonNullable<T>>;

/**
 * Checks a stored object against the bucket's size and type limits through
 * storage-js `info`, and removes it with `remove` when they refuse it. The
 * client controls what a signed upload sends, so only the stored object tells
 * what arrived. `connectBucket` loads this module on the first claim of a
 * bucket with limits, so pages that never claim don't ship it.
 */
export async function verifyStored(
  bucket: {
    check(file: { size?: number; type?: string }): DbError | undefined;
  },
  api: () => StorageBucketApi,
  run: Run,
  evict: (paths: readonly string[]) => void,
  path: string,
): Promise<Result<string>> {
  const info: Result<StorageObjectInfo> = await run(() => api().info(path));

  if (!info.ok) {
    return info;
  }

  const problem = bucket.check({
    ...(typeof info.data.size === "number" ? { size: info.data.size } : {}),
    type: info.data.contentType ?? OCTET_STREAM,
  });

  if (!problem) {
    return ok(path);
  }

  const removed = await run(() => api().remove([path]));

  if (removed.ok) {
    evict([path]);
  }

  return err(problem);
}
