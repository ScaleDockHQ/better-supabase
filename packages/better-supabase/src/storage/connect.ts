import type { DbError } from "../core/errors.ts";
import type { Result } from "../core/result.ts";
import type { TemplateValues } from "../core/template.ts";
import type {
  ClientBucket,
  BucketClient,
  BucketConnectOptions,
  ObjectTarget,
  ReplaceResult,
  StorageClient,
  StoredObject,
  UploadBody,
  ImageTransform,
  UploadOptions,
  UrlOptions,
} from "./bucket.ts";
import type { FolderLister, ListedObject } from "./listing.ts";
import type { StoragePath } from "./path.ts";
import type { StorageSignedUrlEntry } from "./storage-api.ts";
import type { TenantGuard } from "./tenant-scope.ts";
import type { ObjectVersion } from "./versioning.ts";

import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok, toDbError } from "../core/result.ts";
import { temporalMissing } from "../core/temporal-required.ts";
import { isInstant, optionalTemporal } from "../core/temporal.ts";
import { fromStorageError } from "./errors.ts";
import { inScope } from "./layouts.ts";
import { sendable, xhrConstructor, xhrUpload } from "./progress.ts";
import { resumableEndpoint, uploadTokenExpiry } from "./resumable.ts";
import { storageApiOf } from "./storage-api.ts";
import { chunks, OCTET_STREAM, rawBody } from "./transfer.ts";
import { ttlSeconds } from "./ttl.ts";
import { transformFor } from "./variants.ts";
import { toVersion } from "./versioning.ts";

/** Folder listings in flight at once while `list` walks a tree. */
const LIST_CONCURRENCY = 4;

/**
 * Paths per batch signing request. Storage signs 1,000 paths in one 13.7 ms
 * request against 1,000 requests of one transaction each.
 */
const SIGN_BATCH = 1000;

/** Signed URLs kept per connected bucket; the oldest goes first. */
const SIGNED_CACHE_SIZE = 500;

/** Runs at most `limit` of the calls passed to the returned function at once. */
function pool(limit: number): <T>(fn: () => Promise<T>) => Promise<T> {
  let active = 0;
  const waiting: (() => void)[] = [];

  return async (fn) => {
    if (active < limit) {
      active += 1;
    } else {
      await new Promise<void>((resolve) => {
        waiting.push(resolve);
      });
    }

    try {
      return await fn();
    } finally {
      const next = waiting.shift();

      if (next) {
        next();
      } else {
        active -= 1;
      }
    }
  };
}

function bodyInfo(
  body: UploadBody,
  contentType: string | undefined,
): { size?: number; type?: string } {
  const info: { size?: number; type?: string } = {};

  if (typeof Blob !== "undefined" && body instanceof Blob) {
    info.size = body.size;

    if (body.type) {
      info.type = body.type;
    }
  } else if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
    info.size = body.byteLength;
  }

  if (contentType) {
    info.type = contentType;
  }

  return info;
}

/** Rejects with the signal's reason when it aborts before `promise` settles. */
async function abortable<T>(
  promise: PromiseLike<T>,
  signal: AbortSignal | undefined,
): Promise<T> {
  if (!signal) {
    return promise;
  }

  signal.throwIfAborted();
  let abort = () => {};

  const aborted = new Promise<never>((_, reject) => {
    abort = () => {
      const reason: unknown = signal.reason;
      reject(reason instanceof Error ? reason : new Error(String(reason)));
    };

    signal.addEventListener("abort", abort, { once: true });
  });

  try {
    return await Promise.race([promise, aborted]);
  } finally {
    signal.removeEventListener("abort", abort);
  }
}

function isErrorResult(value: unknown): value is { ok: false; error: DbError } {
  // SAFETY: value is a non-null object here, and each property read is type-checked.
  return (
    typeof value === "object" &&
    value !== null &&
    (value as { ok?: unknown }).ok === false &&
    "error" in value
  );
}

export function connectBucket<
  P extends string,
  Id extends string,
  V extends string = never,
>(
  bucket: ClientBucket<P, Id, V>,
  client: StorageClient,
  resolveTarget: (target: ObjectTarget<P, Id>) => StoragePath<Id>,
  connectOptions: BucketConnectOptions,
  guard: TenantGuard | undefined,
): BucketClient<P, Id, V> {
  const resolve = (target: ObjectTarget<P, Id>): StoragePath<Id> => {
    const path = resolveTarget(target);

    return guard ? guard.path(path) : path;
  };

  const scopedWithin = (
    within: Partial<TemplateValues<P>> | undefined,
  ): Partial<TemplateValues<P>> =>
    guard ? { ...within, [guard.param]: guard.within(within) } : (within ?? {});

  const storage = storageApiOf(client);
  const api = () => storage.from(bucket.id);

  const signed = connectOptions.cacheSignedUrls
    ? new Map<string, { readonly url: string; readonly until: number }>()
    : undefined;

  const signedEpochs = signed ? new Map<string, number>() : undefined;

  /** Drops cached signed URLs for `paths`; keys start with the JSON-quoted path. */
  const evict = (paths: readonly string[]) => {
    if (!signed || !signedEpochs) {
      return;
    }

    for (const path of paths) {
      signedEpochs.set(path, (signedEpochs.get(path) ?? 0) + 1);
    }

    if (signed.size === 0) {
      return;
    }

    const prefixes = paths.map((path) => `[${JSON.stringify(path)},`);

    for (const key of signed.keys()) {
      if (prefixes.some((prefix) => key.startsWith(prefix))) {
        signed.delete(key);
      }
    }
  };

  const run = <T>(
    fn: () => PromiseLike<{ data: T; error: unknown }>,
  ): AsyncResult<NonNullable<T>> =>
    AsyncResult.from(async () => {
      try {
        const { data, error } = await fn();

        // SAFETY: the null check above excludes null data.
        return error || data === null
          ? err(fromStorageError(error, bucket.id))
          : ok(data as NonNullable<T>);
      } catch (cause) {
        return err(fromStorageError(cause, bucket.id));
      }
    });

  const claim = (path: string): AsyncResult<unknown> => {
    if (!storage.claimSignedUpload) {
      return AsyncResult.ok(path);
    }

    const claiming = storage.claimSignedUpload(bucket.id, path);

    return run(() => claiming);
  };

  const fileOptions = (
    options: UploadOptions | undefined,
    contentType: string | undefined,
  ) => ({
    ...(contentType ? { contentType } : {}),
    ...(options?.cacheControl ? { cacheControl: options.cacheControl } : {}),
    ...(options?.metadata ? { metadata: { ...options.metadata } } : {}),
    upsert: options?.upsert ?? false,
  });

  const download = (value: boolean | string | undefined) =>
    value === undefined ? {} : { download: value };

  const transformOf = (transform: ImageTransform<V> | undefined) =>
    transformFor(bucket.id, bucket.variants, transform);

  const urlExtras = (options: Omit<UrlOptions<V>, "ttl"> | undefined) => {
    const transform = transformOf(options?.transform);

    return {
      ...download(options?.download),
      ...(transform ? { transform: { ...transform } } : {}),
      ...(options?.cacheNonce ? { cacheNonce: options.cacheNonce } : {}),
      ...(options?.versionId ? { versionId: options.versionId } : {}),
    };
  };

  const upload: BucketClient<P, Id>["upload"] = (target, body, options) =>
    AsyncResult.from(async () => {
      options?.signal?.throwIfAborted();
      const path = resolve(target);
      const contentType = options?.contentType;
      const raw = rawBody(body, contentType);
      const problem = bucket.check(bodyInfo(body, raw.contentType));

      if (problem) {
        return err(problem);
      }

      const Request = options?.onProgress ? xhrConstructor() : undefined;

      if (
        options?.onProgress &&
        Request &&
        !options.metadata &&
        sendable(body)
      ) {
        const reserved = await run(() =>
          api().createSignedUploadUrl(
            path,
            options.upsert ? { upsert: true } : undefined,
          ),
        );

        if (!reserved.ok) {
          return reserved;
        }

        const failure = await xhrUpload(
          Request,
          reserved.data.signedUrl,
          body,
          {
            contentType,
            cacheControl: options.cacheControl,
            upsert: options.upsert ?? false,
            signal: options.signal,
            onProgress: options.onProgress,
          },
        );

        if (failure) {
          return err(fromStorageError(failure, bucket.id));
        }

        const claimed = await claim(path);

        if (!claimed.ok) {
          evict([path]);

          return claimed;
        }

        evict([path]);

        return ok({ path });
      }

      // storage-js `upload` takes no signal, so an abort settles the result
      // early instead of cancelling the request.
      return run(() =>
        abortable(
          api().upload(path, raw.body, fileOptions(options, raw.contentType)),
          options?.signal,
        ),
      ).map(() => {
        evict([path]);
        options?.onProgress?.(1);

        return { path };
      });
    });

  const remove: BucketClient<P, Id>["remove"] = (targets) =>
    AsyncResult.from(async () => {
      const paths = targets.map(resolve);

      if (paths.length === 0) {
        return ok([]);
      }

      return run(() => api().remove(paths)).map(() => {
        evict(paths);

        return paths;
      });
    });

  const transfer =
    (method: "copy" | "move"): BucketClient<P, Id>["copy"] =>
    (from, to, options) =>
      AsyncResult.from(async () => {
        const [source, path] = [resolve(from), resolve(to)];

        const result = run<unknown>(() =>
          api()[method](
            source,
            path,
            options?.versionId
              ? { sourceVersionId: options.versionId }
              : undefined,
          ),
        );

        return result.map(() => {
          evict(method === "move" ? [source, path] : [path]);

          return { path };
        });
      });

  const versions: BucketClient<P, Id>["versions"] = (target, options) =>
    AsyncResult.from(async () => {
      const path = resolve(target);
      const out: ObjectVersion[] = [];

      for (let cursor: string | undefined; ;) {
        options?.signal?.throwIfAborted();

        const { data, error } = await api().listV2(
          {
            prefix: path,
            exactMatch: true,
            noncurrentVersions: "include",
            deleteMarkers: "include",
            sortBy: { column: "created_at", order: "desc" },
            ...(cursor ? { cursor } : {}),
          },
          options?.signal ? { signal: options.signal } : {},
        );

        if (error) {
          return err(fromStorageError(error, bucket.id));
        }

        for (const item of data.objects) {
          const version = toVersion(item);

          if (version) {
            out.push(version);
          }
        }

        if (!data.hasNext || !data.nextCursor) {
          return ok(out);
        }

        cursor = data.nextCursor;
      }
    });

  const toObject = (item: ListedObject): StoredObject => {
    // SAFETY: Storage returns object metadata as JSON with optional size
    // and type fields.
    const metadata = (item.metadata ?? {}) as {
      size?: number;
      mimetype?: string;
    };

    return {
      path: item.path,
      ...(typeof metadata.size === "number" ? { size: metadata.size } : {}),
      ...(metadata.mimetype ? { contentType: metadata.mimetype } : {}),
      createdAt: item.created_at,
      updatedAt: item.updated_at,
    };
  };

  // The lister loads on the first listing, so a page that only uploads,
  // downloads or signs doesn't ship it in its first-load JavaScript.
  let lister: Promise<FolderLister> | undefined;

  const page: FolderLister = async (folder, cursor, signal) => {
    lister ??= import("./listing.ts").then((listing) =>
      listing.folderLister(api, bucket.id),
    );

    return (await lister)(folder, cursor, signal);
  };

  const walk = async (
    folder: string,
    signal: AbortSignal | undefined,
    request: <T>(fn: () => Promise<T>) => Promise<T>,
  ): Promise<StoredObject[]> => {
    const parts: (StoredObject | Promise<StoredObject[]>)[] = [];

    for (let cursor: string | number | undefined; ;) {
      const listed = await request(() => page(folder, cursor, signal));

      for (const entry of listed.entries) {
        if (entry.folder) {
          const nested = walk(entry.path, signal, request);
          // Awaited below in order; this only keeps an early failure from
          // going unhandled while an earlier sibling is still pending.
          nested.catch(() => undefined);
          parts.push(nested);
        } else {
          parts.push(toObject(entry.object));
        }
      }

      if (listed.next === undefined) {
        break;
      }

      cursor = listed.next;
    }

    const out: StoredObject[] = [];

    for (const part of parts) {
      if (part instanceof Promise) {
        for (const each of await part) {
          out.push(each);
        }
      } else {
        out.push(part);
      }
    }

    return out;
  };

  /**
   * Walks `folder` one listing page at a time, depth first, in `list` order.
   *
   * @yields {StoredObject} Each stored object under `folder`.
   */
  async function* stream(
    folder: string,
    signal: AbortSignal | undefined,
  ): AsyncGenerator<StoredObject> {
    for (let cursor: string | number | undefined; ;) {
      const listed = await page(folder, cursor, signal);

      for (const entry of listed.entries) {
        if (entry.folder) {
          yield* stream(entry.path, signal);
        } else {
          yield toObject(entry.object);
        }
      }

      if (listed.next === undefined) {
        return;
      }

      cursor = listed.next;
    }
  }

  /**
   * The folder to walk, or an error for the bucket root without `root: true`:
   * under row level security every top-level folder is checked against every
   * policy, so even list v2 takes 70 ms there on 100,000 objects against 0.27
   * ms inside one tenant's folder.
   */
  const walkRoot = (
    within: Partial<TemplateValues<P>> | undefined,
    root: boolean | undefined,
  ): Result<string> => {
    const folder = bucket.prefix(scopedWithin(within));

    return folder === "" && root !== true
      ? err(
          dbError(
            "invalid_request",
            `Listing the root of bucket ${bucket.id} reads every top-level folder. Pass \`within\` to list one folder, or \`root: true\` with the secret key.`,
            { table: bucket.id },
          ),
        )
      : ok(folder);
  };

  const list: BucketClient<P, Id>["list"] = (within, options) =>
    AsyncResult.from(async () => {
      const folder = walkRoot(within, options?.root);

      if (!folder.ok) {
        return folder;
      }

      return ok(
        await walk(folder.data, options?.signal, pool(LIST_CONCURRENCY)),
      );
    }).mapError((error) => ({ ...error, table: bucket.id }));

  const signedUrl: BucketClient<P, Id, V>["signedUrl"] = (target, options) =>
    AsyncResult.from(async () => {
      const path = resolve(target);
      const ttl = ttlSeconds(options?.ttl);

      if (!Number.isFinite(ttl) || ttl <= 0) {
        return err(
          dbError(
            "invalid_request",
            `Signed URL ttl must be a positive finite number of seconds, got ${String(ttl)}`,
            { table: bucket.id },
          ),
        );
      }

      const key = signed
        ? JSON.stringify([
            path,
            ttl,
            transformOf(options?.transform),
            options?.download,
            options?.cacheNonce,
            options?.versionId,
          ])
        : "";

      const cached = signed?.get(key);

      if (cached) {
        if (cached.until > Date.now()) {
          return ok(cached.url);
        }

        signed?.delete(key);
      }

      const epoch = signedEpochs?.get(path) ?? 0;

      const result = await run(() =>
        api().createSignedUrl(path, ttl, urlExtras(options)),
      ).map((data) => data.signedUrl);

      if (signed && result.ok && (signedEpochs?.get(path) ?? 0) === epoch) {
        const margin = Math.min(60, ttl / 10);

        if (signed.size >= SIGNED_CACHE_SIZE) {
          const oldest = signed.keys().next();

          if (!oldest.done) {
            signed.delete(oldest.value);
          }
        }

        signed.set(key, {
          url: result.data,
          until: Date.now() + (ttl - margin) * 1000,
        });
      }

      return result;
    });

  /**
   * Checks the stored object against the bucket's limits (`stored-check.ts`,
   * loaded on first use). Makes no request for a bucket without limits.
   */
  const verifyStored = (path: string): AsyncResult<string> =>
    (bucket.allowedMimeTypes?.length ?? 0) === 0 &&
    bucket.fileSizeLimit === undefined
      ? AsyncResult.ok(path)
      : AsyncResult.from(async () =>
          (await import("./stored-check.ts")).verifyStored(
            bucket,
            api,
            run,
            evict,
            path,
          ),
        );

  return {
    bucket,
    path: (target) => {
      try {
        return ok(resolve(target));
      } catch (cause) {
        return err(toDbError(cause));
      }
    },
    upload,
    download: (target, options) =>
      AsyncResult.from(async () => {
        const maxBytes = options?.maxBytes;

        if (
          maxBytes !== undefined &&
          (!Number.isFinite(maxBytes) || maxBytes < 1)
        ) {
          return err(
            dbError(
              "invalid_request",
              `Download maxBytes must be a positive finite number, got ${String(maxBytes)}`,
              { table: bucket.id },
            ),
          );
        }

        const path = resolve(target);

        const result = await run(() =>
          api().download(
            path,
            options?.versionId ? { versionId: options.versionId } : {},
            options?.signal ? { signal: options.signal } : {},
          ),
        );

        if (
          result.ok &&
          maxBytes !== undefined &&
          result.data.size > maxBytes
        ) {
          return err(
            dbError(
              "invalid_request",
              `Downloaded object "${path}" is ${String(result.data.size)} bytes, exceeding maxBytes (${String(maxBytes)})`,
              { table: bucket.id },
            ),
          );
        }

        return result;
      }),
    downloadStream: (target, options) =>
      AsyncResult.from(async () => {
        const maxBytes = options?.maxBytes;

        if (
          maxBytes !== undefined &&
          (!Number.isFinite(maxBytes) || maxBytes < 1)
        ) {
          return err(
            dbError(
              "invalid_request",
              `Download maxBytes must be a positive finite number, got ${String(maxBytes)}`,
              { table: bucket.id },
            ),
          );
        }

        const path = resolve(target);

        const pending = api().download(
          path,
          options?.versionId ? { versionId: options.versionId } : {},
          options?.signal ? { signal: options.signal } : {},
        );

        const streamResult =
          typeof pending.asStream === "function"
            ? await run(() => pending.asStream!())
            : await run(() => pending).map((blob): ReadableStream<Uint8Array> =>
                blob.stream(),
              );

        if (!streamResult.ok || maxBytes === undefined) {
          return streamResult;
        }

        let total = 0;

        const bounded = streamResult.data.pipeThrough(
          new TransformStream<Uint8Array, Uint8Array>({
            transform(chunk, controller) {
              total += chunk.byteLength;

              if (total > maxBytes) {
                controller.error(
                  new RangeError(
                    `Downloaded stream "${path}" exceeded maxBytes (${String(maxBytes)})`,
                  ),
                );

                return;
              }

              controller.enqueue(chunk);
            },
          }),
        );

        return ok(bounded);
      }),
    exists: (target) =>
      AsyncResult.from(async () => {
        const path = resolve(target);
        let found: { data: boolean; error: unknown };

        try {
          found = await api().exists(path);
        } catch (cause) {
          return err(fromStorageError(cause, bucket.id));
        }

        if (found.data && !found.error) {
          return ok(true);
        }

        if (!found.error) {
          return ok(false);
        }

        // Only a 400 or 404 means missing; a denied or failed check is an error.
        const error = fromStorageError(found.error, bucket.id);

        return error.status === 400 || error.status === 404
          ? ok(false)
          : err(error);
      }),
    remove,
    copy: transfer("copy"),
    move: transfer("move"),
    versions,
    removeVersions: (target, versionIds) =>
      AsyncResult.from(async () => {
        const path = resolve(target);

        if (versionIds.length === 0) {
          return ok([]);
        }

        return run(() =>
          api().remove(versionIds.map((versionId) => ({ path, versionId }))),
        ).map(() => {
          evict([path]);

          return versionIds;
        });
      }),
    purgeCache: (target, options) =>
      AsyncResult.from(async () => {
        const path = resolve(target);

        return run(() =>
          api().purgeCache(
            path,
            options?.transformations ? { transformations: true } : {},
            options?.signal ? { signal: options.signal } : {},
          ),
        ).map(() => undefined);
      }),
    list,
    signedUrl,
    signedUrls: (targets, options) =>
      AsyncResult.from(async () => {
        const paths = targets.map(resolve);

        if (paths.length === 0) {
          return ok([]);
        }

        const ttl = ttlSeconds(options?.ttl);

        if (!Number.isFinite(ttl) || ttl <= 0) {
          return err(
            dbError(
              "invalid_request",
              `Signed URL ttl must be a positive finite number of seconds, got ${String(ttl)}`,
              { table: bucket.id },
            ),
          );
        }

        const extras = {
          ...download(options?.download),
          ...(options?.cacheNonce ? { cacheNonce: options.cacheNonce } : {}),
        };

        const signedBatches: StorageSignedUrlEntry[] = [];

        for (const batch of chunks(paths, SIGN_BATCH)) {
          const signedBatch = await run(() =>
            api().createSignedUrls(batch, ttlSeconds(options?.ttl), extras),
          );

          if (!signedBatch.ok) {
            return signedBatch;
          }

          signedBatches.push(...signedBatch.data);
        }

        return AsyncResult.ok(signedBatches).andThen((data) => {
          const failed = data.find(
            (entry) => entry.error !== null || !entry.signedUrl,
          );

          if (failed) {
            return Promise.resolve(
              err(
                dbError(
                  "not_found",
                  failed.error ?? `No URL for ${String(failed.path)}`,
                  { table: bucket.id },
                ),
              ),
            );
          }

          // SAFETY: the failure check above returned early, so every entry has
          // a signed URL.
          return Promise.resolve(ok(data.map((entry) => entry.signedUrl!)));
        });
      }),
    publicUrl(target, options) {
      try {
        return ok(
          api().getPublicUrl(resolve(target), urlExtras(options)).data
            .publicUrl,
        );
      } catch (cause) {
        return err(toDbError(cause));
      }
    },
    renderUrl(target, transform, options) {
      if (!bucket.public) {
        return signedUrl(target, { ...options, transform });
      }

      return AsyncResult.from(() =>
        Promise.resolve(
          ok(
            api().getPublicUrl(
              resolve(target),
              urlExtras({ ...options, transform }),
            ).data.publicUrl,
          ),
        ),
      );
    },
    replace: (target, body, options = {}) =>
      AsyncResult.from<ReplaceResult<Id>>(async () => {
        const path = resolve(target);

        const previous =
          typeof options.previous === "string"
            ? resolve(options.previous)
            : null;

        const same = previous === path;

        const uploaded = await upload(path, body, {
          ...options,
          upsert: same || (options.upsert ?? false),
        });

        if (!uploaded.ok) {
          return uploaded;
        }

        const undo = async (error: DbError) => {
          if (!same) {
            await remove([path]);
          }

          return err(error);
        };

        try {
          options.signal?.throwIfAborted();
          const outcome: unknown = await options.commit?.(path);

          if (isErrorResult(outcome)) {
            return await undo(outcome.error);
          }
        } catch (cause) {
          return undo(fromStorageError(cause, bucket.id));
        }

        if (!previous || same) {
          return ok({ path, removed: null });
        }

        const removed = await run(() => api().remove([previous]));

        if (removed.ok) {
          evict([previous]);
        }

        return ok(
          removed.ok
            ? { path, removed: previous }
            : { path, removed: null, cleanup: removed.error },
        );
      }),
    reserve: (target, options) =>
      AsyncResult.from(async () => {
        const path = resolve(target);

        return run(() =>
          api().createSignedUploadUrl(
            path,
            options?.upsert ? { upsert: true } : undefined,
          ),
        ).map((data) => ({
          path: data.path,
          token: data.token,
          signedUrl: data.signedUrl,
        }));
      }),
    // Storage doesn't bind a signed resumable upload to a size or content type
    // (supabase/storage#1779); only the bucket's limits apply until it does.
    reserveResumable: (target, options) =>
      AsyncResult.from(async () => {
        const path = resolve(target);
        const upsert = options?.upsert ?? false;
        const contentType = options?.contentType ?? OCTET_STREAM;
        const problem = bucket.check({ type: contentType });

        if (problem) {
          return err(problem);
        }

        return run(() =>
          api().createSignedUploadUrl(path, upsert ? { upsert } : undefined),
        ).map((data) => ({
          path: data.path,
          token: data.token,
          signedUrl: data.signedUrl,
          bucket: bucket.id,
          tusEndpoint: resumableEndpoint(
            data.signedUrl,
            options?.direct === undefined ? {} : { direct: options.direct },
          ),
          expiresAt: uploadTokenExpiry(
            data.token,
            options?.now?.() ?? Date.now(),
          ),
          headers: {
            "x-signature": data.token,
            "x-upsert": upsert ? "true" : "false",
          },
          // Always name the type, so Storage records it; `claimReserved`
          // checks the stored object against the bucket as well.
          metadata: {
            bucketName: bucket.id,
            objectName: data.path,
            contentType,
          },
        }));
      }),
    uploadReserved: (reservation, body, options) =>
      AsyncResult.from(async () => {
        options?.signal?.throwIfAborted();
        const path = resolve(reservation.path);
        const raw = rawBody(body, options?.contentType);
        const problem = bucket.check(bodyInfo(body, raw.contentType));

        if (problem) {
          return err(problem);
        }

        return run(() =>
          api().uploadToSignedUrl(
            path,
            reservation.token,
            raw.body,
            fileOptions(options, raw.contentType),
          ),
        ).map(() => {
          evict([path]);

          return { path };
        });
      }),
    claimReserved: (reservation) =>
      AsyncResult.from(async () => {
        const path = resolve(reservation.path);
        const stored = await verifyStored(path);

        if (!stored.ok) {
          return stored;
        }

        return claim(path).map(() => ({ path }));
      }),
    sweep: (options) =>
      AsyncResult.from(async () => {
        const namespace = optionalTemporal();

        if (namespace === undefined) {
          return err(temporalMissing());
        }

        const now = options.now?.() ?? namespace.Now.instant();

        const cutoff = isInstant(options.olderThan)
          ? options.olderThan.epochMilliseconds
          : now.epochMilliseconds - options.olderThan.total("milliseconds");

        const scope = scopedWithin(options.within);
        const folder = walkRoot(options.within, options.root);

        if (!folder.ok) {
          return folder;
        }

        const size = options.batchSize ?? 100;
        const orphans: string[] = [];
        const removed: string[] = [];
        let scanned = 0;
        let batch: string[] = [];

        const check = async () => {
          options.signal?.throwIfAborted();
          const keep = new Set(await options.referenced(batch));

          for (const path of batch) {
            if (!keep.has(path)) {
              orphans.push(path);
            }
          }

          batch = [];
        };

        try {
          for await (const object of stream(folder.data, options.signal)) {
            scanned += 1;

            if (!inScope(bucket.match(object.path), scope)) {
              continue;
            }

            // Storage sends ISO text; epoch milliseconds compare directly.
            const created = Date.parse(
              object.createdAt ?? object.updatedAt ?? "",
            );

            if (!Number.isFinite(created) || created >= cutoff) {
              continue;
            }

            batch.push(object.path);

            if (batch.length >= size) {
              await check();
            }
          }

          if (batch.length > 0) {
            await check();
          }
        } catch (cause) {
          return err({ ...toDbError(cause), table: bucket.id });
        }

        // Removing only after the walk keeps a page from shifting under a
        // cursor or, on list v1, an offset.
        for (let index = 0; index < orphans.length && !options.dryRun;) {
          options.signal?.throwIfAborted();
          const chunk = orphans.slice(index, index + size);
          const result = await run(() => api().remove(chunk));

          if (!result.ok) {
            return result;
          }

          evict(chunk);
          removed.push(...chunk);
          index += size;
        }

        return ok({ scanned, orphans, removed });
      }),
  };
}
