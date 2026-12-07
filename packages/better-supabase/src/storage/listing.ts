import type { DbError } from "../core/errors.ts";
import type { StorageBucketApi, StorageListV2Result } from "./storage-api.ts";

import { DbException } from "../core/errors.ts";
import { fromStorageError } from "./errors.ts";

/** Entries per listing request, the most either list route returns. */
const LIST_PAGE = 1000;

/** An object a folder listing returned, with its full path. */
export interface ListedObject {
  readonly path: string;
  readonly metadata: unknown;
  readonly created_at: string | null;
  readonly updated_at: string | null;
}

/** One entry of a folder: a nested folder to walk, or an object. */
export type ListedEntry =
  | { readonly folder: true; readonly path: string }
  | {
      readonly folder: false;
      readonly path: string;
      readonly object: ListedObject;
    };

export interface ListedPage {
  /** The entries of this page, ordered by full path in byte order. */
  readonly entries: readonly ListedEntry[];
  /** Pass to the next call for the following page; absent on the last page. */
  readonly next: string | number | undefined;
}

/** Lists one page of one folder level. */
export type FolderLister = (
  folder: string,
  cursor: string | number | undefined,
  signal: AbortSignal | undefined,
) => Promise<ListedPage>;

/** Byte order, the "C" collation Storage sorts and pages names in. */
function byPath(a: ListedEntry, b: ListedEntry): number {
  if (a.path === b.path) {
    return 0;
  }

  return a.path < b.path ? -1 : 1;
}

function fail(error: DbError): never {
  throw new DbException(error);
}

/**
 * Lists folders with list v2 (`/object/list-v2`), which pages by cursor, and
 * falls back to list v1 (`/object/list`) with offsets on a Storage server or a
 * `StorageApi` without v2.
 *
 * List v1 walks every skipped row again on each page, and under row level
 * security each one is a sequential scan row: on 100,000 objects a user waits
 * 287 ms for the first page and 87 s at offset 49,000, against 1 ms at any
 * depth for v2 (supabase/storage#1678). Both list one folder level; v2 returns
 * full paths and folders that end in `/`, v1 returns names relative to the
 * folder with folders marked by a `null` id. Entries come back in byte order of
 * the full path either way, so a folder no longer sorts before the objects next
 * to it as it did with v1 alone.
 */
export function folderLister(
  api: () => StorageBucketApi,
  bucket: string,
): FolderLister {
  // Set once a server answers that it has no list v2; every later folder of
  // this connection lists with v1.
  let v1 = false;

  const listV1: FolderLister = async (folder, cursor, signal) => {
    const offset = typeof cursor === "number" ? cursor : 0;

    const { data, error } = await api().list(
      folder,
      { limit: LIST_PAGE, offset, sortBy: { column: "name", order: "asc" } },
      signal ? { signal } : {},
    );

    if (error) {
      fail(fromStorageError(error, bucket));
    }

    const entries = data.map((item): ListedEntry => {
      const path = folder ? `${folder}/${item.name}` : item.name;

      return item.id === null
        ? { folder: true, path }
        : {
            folder: false,
            path,
            object: {
              path,
              metadata: item.metadata,
              created_at: item.created_at,
              updated_at: item.updated_at,
            },
          };
    });

    return {
      entries: entries.toSorted(byPath),
      next: data.length < LIST_PAGE ? undefined : offset + LIST_PAGE,
    };
  };

  return async (folder, cursor, signal) => {
    signal?.throwIfAborted();
    const bucketApi = api();

    if (
      v1 ||
      typeof bucketApi.listV2 !== "function" ||
      typeof cursor === "number"
    ) {
      return listV1(folder, cursor, signal);
    }

    const prefix = folder ? `${folder}/` : "";
    let data: StorageListV2Result | null = null;
    let failure: unknown;

    try {
      const response = await bucketApi.listV2(
        {
          prefix,
          limit: LIST_PAGE,
          with_delimiter: true,
          sortBy: { column: "name", order: "asc" },
          ...(typeof cursor === "string" ? { cursor } : {}),
        },
        signal ? { signal } : {},
      );

      ({ data } = response);
      failure = response.error;
    } catch (cause) {
      failure = cause;
    }

    if (failure || !data) {
      const error = fromStorageError(failure, bucket);

      // Only the first page may fall back: a v1 offset can't continue a cursor.
      if (error.kind === "unsupported" && cursor === undefined) {
        v1 = true;

        return listV1(folder, undefined, signal);
      }

      return fail(error);
    }

    const strip = (name: string): string =>
      name.endsWith("/") ? name.slice(0, -1) : name;

    // `name` is the full path. Storage sets `key` to the name inside the
    // folder, although the storage-js comments call it the full key.
    const entries: ListedEntry[] = [
      ...data.folders.map((entry): ListedEntry => ({
        folder: true,
        path: strip(entry.name),
      })),
      ...data.objects.map((item): ListedEntry => {
        const path = item.name;

        return {
          folder: false,
          path,
          object: {
            path,
            metadata: item.metadata,
            created_at: item.created_at,
            updated_at: item.updated_at,
          },
        };
      }),
    ];

    return {
      entries: entries.toSorted(byPath),
      next: data.hasNext && data.nextCursor ? data.nextCursor : undefined,
    };
  };
}
