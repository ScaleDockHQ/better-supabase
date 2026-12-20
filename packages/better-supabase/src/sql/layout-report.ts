import type { BlockSqlFile } from "./module-types.ts";
import type { SqlObjectKind, SqlStatementMeta } from "./structured.ts";

import { extractSqlObjects } from "./structured.ts";

/** File ownership classification summary compatible with `classifySqlFiles`. */
export interface SqlFileOwnershipSummary {
  readonly created: readonly string[];
  readonly updated: readonly string[];
  readonly unchanged: readonly string[];
  readonly removed: readonly string[];
  readonly unmanaged: readonly string[];
}

export interface LayoutChangeEntry {
  readonly identity: string;
  readonly kind: SqlObjectKind;
  readonly schema: string;
  readonly change: "added" | "removed" | "changed" | "moved";
  readonly beforePath?: string;
  readonly afterPath?: string;
  readonly reason: string;
}

export interface LayoutDependencyChange {
  readonly identity: string;
  readonly change: "added" | "removed";
  readonly dependency: string;
  readonly reason: string;
}

export interface LayoutConversionReport {
  readonly files: SqlFileOwnershipSummary;
  readonly objects: readonly LayoutChangeEntry[];
  readonly grants: readonly LayoutChangeEntry[];
  readonly indexes: readonly LayoutChangeEntry[];
  readonly dependencies: readonly LayoutDependencyChange[];
  readonly equivalent: boolean;
  readonly reasons: readonly string[];
}

interface IndexedMeta {
  readonly meta: SqlStatementMeta;
  readonly path: string;
  readonly normalizedSql: string;
}

/** Normalizes whitespace and comments out of SQL for semantic comparison. */
function normalizeSqlForCompare(sql: string): string {
  return sql
    .replaceAll(/--[^\n]*/g, "")
    .replaceAll(/\/\*[\s\S]*?\*\//g, "")
    .replaceAll(/\s+/g, " ")
    .replaceAll(/\s*\(\s*/g, "(")
    .replaceAll(/\s*\)\s*/g, ")")
    .replaceAll(/\s*,\s*/g, ", ")
    .replace(/;\s*$/, "")
    .trim();
}

function indexSchemaFiles(
  files: readonly BlockSqlFile[],
): ReadonlyMap<string, IndexedMeta> {
  const index = new Map<string, IndexedMeta>();

  for (const file of files) {
    if (file.kind !== "schema") {
      continue;
    }

    const objects = file.objects ?? extractSqlObjects(file.contents);

    for (const meta of objects) {
      index.set(meta.identity, {
        meta,
        path: file.path,
        normalizedSql: normalizeSqlForCompare(meta.sql),
      });
    }
  }

  return index;
}

function emptyOwnership(
  before: readonly BlockSqlFile[],
  after: readonly BlockSqlFile[],
): SqlFileOwnershipSummary {
  const beforeMap = new Map(before.map((f) => [f.path, f.contents]));
  const afterPaths = new Set(after.map((f) => f.path));

  const created: string[] = [];
  const updated: string[] = [];
  const unchanged: string[] = [];

  for (const file of after) {
    const existing = beforeMap.get(file.path);

    if (existing === undefined) {
      created.push(file.path);
    } else if (existing === file.contents) {
      unchanged.push(file.path);
    } else {
      updated.push(file.path);
    }
  }

  const removed = [...beforeMap.keys()]
    .filter((path) => !afterPaths.has(path))
    .toSorted();

  return { created, updated, unchanged, removed, unmanaged: [] };
}

/**
 * Compares two rendered SQL layouts (e.g. flat vs structured) and reports
 * changed objects, grants, indexes, dependencies, and human-readable reasons.
 */
export function compareSqlLayouts(
  before: readonly BlockSqlFile[],
  after: readonly BlockSqlFile[],
  ownership?: SqlFileOwnershipSummary,
): LayoutConversionReport {
  const beforeMap = indexSchemaFiles(before);
  const afterMap = indexSchemaFiles(after);

  const objects: LayoutChangeEntry[] = [];
  const grants: LayoutChangeEntry[] = [];
  const indexes: LayoutChangeEntry[] = [];
  const dependencies: LayoutDependencyChange[] = [];
  const reasons: string[] = [];

  let semanticDiff = false;

  const pushEntry = (entry: LayoutChangeEntry): void => {
    if (entry.kind === "grant" || entry.kind === "revoke") {
      grants.push(entry);
    } else if (entry.kind === "index") {
      indexes.push(entry);
    } else {
      objects.push(entry);
    }
  };

  const allIdentities = new Set([...beforeMap.keys(), ...afterMap.keys()]);

  for (const identity of [...allIdentities].toSorted()) {
    const prev = beforeMap.get(identity);
    const next = afterMap.get(identity);

    if (prev === undefined && next !== undefined) {
      semanticDiff = true;
      const reason = `Added ${next.meta.kind} ${identity} in ${next.path}`;
      pushEntry({
        identity,
        kind: next.meta.kind,
        schema: next.meta.schema,
        change: "added",
        afterPath: next.path,
        reason,
      });
      reasons.push(reason);
      continue;
    }

    if (prev !== undefined && next === undefined) {
      semanticDiff = true;
      const reason = `Removed ${prev.meta.kind} ${identity} from ${prev.path}`;
      pushEntry({
        identity,
        kind: prev.meta.kind,
        schema: prev.meta.schema,
        change: "removed",
        beforePath: prev.path,
        reason,
      });
      reasons.push(reason);
      continue;
    }

    if (prev !== undefined && next !== undefined) {
      if (prev.normalizedSql !== next.normalizedSql) {
        semanticDiff = true;
        const reason = `Modified ${next.meta.kind} ${identity} (${prev.path} to ${next.path})`;
        pushEntry({
          identity,
          kind: next.meta.kind,
          schema: next.meta.schema,
          change: "changed",
          beforePath: prev.path,
          afterPath: next.path,
          reason,
        });
        reasons.push(reason);
      } else if (prev.path !== next.path) {
        const reason = `Moved ${next.meta.kind} ${identity} from ${prev.path} to ${next.path}`;
        pushEntry({
          identity,
          kind: next.meta.kind,
          schema: next.meta.schema,
          change: "moved",
          beforePath: prev.path,
          afterPath: next.path,
          reason,
        });
      }

      const prevDeps = new Set(prev.meta.dependencies);
      const nextDeps = new Set(next.meta.dependencies);

      for (const dep of nextDeps) {
        if (!prevDeps.has(dep)) {
          semanticDiff = true;
          const reason = `${identity} gained dependency ${dep}`;
          dependencies.push({
            identity,
            change: "added",
            dependency: dep,
            reason,
          });
          reasons.push(reason);
        }
      }

      for (const dep of prevDeps) {
        if (!nextDeps.has(dep)) {
          semanticDiff = true;
          const reason = `${identity} dropped dependency ${dep}`;
          dependencies.push({
            identity,
            change: "removed",
            dependency: dep,
            reason,
          });
          reasons.push(reason);
        }
      }
    }
  }

  return {
    files: ownership ?? emptyOwnership(before, after),
    objects,
    grants,
    indexes,
    dependencies,
    equivalent: !semanticDiff,
    reasons,
  };
}
