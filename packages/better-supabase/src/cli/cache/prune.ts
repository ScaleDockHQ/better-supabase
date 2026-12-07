import { readdir, rm, stat } from "node:fs/promises";
import { resolve } from "node:path";

import { cacheRoot } from "./store.ts";

/**
 * Catalog snapshots kept, most recently used first. Each database the CLI
 * introspects (a stack per worktree, say) gets its own file of 20 MB or more on
 * a large schema, and nothing else removes them.
 */
const SNAPSHOTS_KEPT = 3;

/**
 * Entries earlier releases wrote that nothing reads any more: the parse cache
 * ADR 1212 removed, and the parse markers of rendered modules that the fact
 * store replaced (ADR 1308).
 */
const RETIRED = ["parse", "parsed-ok"] as const;

const SNAPSHOT = /^snapshot-[0-9a-f]+\.json$/;

/**
 * Deletes what the cache folder under `root` no longer needs: retired entries
 * and all but the newest catalog snapshots. A file that can't be removed stays;
 * pruning never fails a run.
 *
 * @param root - The project root.
 * @returns The names removed.
 */
export async function pruneCache(root: string): Promise<readonly string[]> {
  const folder = cacheRoot(root);
  const names = await readdir(folder).catch((): string[] => []);
  const doomed: string[] = RETIRED.filter((name) => names.includes(name));

  const snapshots = await Promise.all(
    names
      .filter((name) => SNAPSHOT.test(name))
      .map(async (name) => ({
        name,
        used: await stat(resolve(folder, name)).then(
          (info) => info.mtimeMs,
          () => 0,
        ),
      })),
  );

  doomed.push(
    ...snapshots
      .toSorted((a, b) => b.used - a.used)
      .slice(SNAPSHOTS_KEPT)
      .map((snapshot) => snapshot.name),
  );

  const removed = await Promise.all(
    doomed.map((name) =>
      rm(resolve(folder, name), { recursive: true, force: true }).then(
        () => name,
        () => undefined,
      ),
    ),
  );

  return removed.filter((name) => name !== undefined);
}
