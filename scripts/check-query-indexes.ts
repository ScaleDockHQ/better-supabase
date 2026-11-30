// Block SQL must filter in a form an index can serve. Postgres never uses an
// index for `x is not distinct from y`, nor for a column cast to text
// (`x."id"::text = $1`), so such a filter reads the whole table. The rendered
// block modules in supabase/schemas/_better_supabase are scanned for the
// first on tenant columns and the second on id columns. Write `notDistinct()`
// from src/sql/shared.ts and
// `better_supabase.try_column_type(value, (null::table).column)` instead.
// The counts that remain sit in query-index-baseline.json, which only
// shrinks: the check fails when a file gains a match and when one loses a
// match the baseline still counts.
import { readdirSync, readFileSync } from "node:fs";

const MODULES = "supabase/schemas/_better_supabase";
const BASELINE = "scripts/query-index-baseline.json";

export const QUERY_PATTERNS = {
  "tenant-not-distinct":
    /\b[a-z_]+\."(?:tenant_id|organization_id|tenant)"\s+is not distinct from\b/g,
  "id-cast-to-text": /\b[a-z_]+\."id"::text\s*=/g,
} as const satisfies Readonly<Record<string, RegExp>>;

/** One count per rendered module file that has a match. */
export interface FileCounts {
  [file: string]: number;
}

/** Per pattern, the files that match it and how often. */
export interface QueryCounts {
  [pattern: string]: FileCounts;
}

/** Rendered module SQL by file name. */
export interface ModuleTexts {
  [file: string]: string;
}

/** Per pattern, the number of matches in each SQL text that has any. */
export function queryPatternCounts(files: ModuleTexts): QueryCounts {
  const counts: QueryCounts = {};

  for (const [name, pattern] of Object.entries(QUERY_PATTERNS)) {
    const perFile: FileCounts = {};

    for (const [file, sql] of Object.entries(files)) {
      const found = sql.match(pattern)?.length ?? 0;

      if (found > 0) {
        perFile[file] = found;
      }
    }

    counts[name] = perFile;
  }

  return counts;
}

/** Problems where `counts` differs from `baseline`. */
export function queryIndexProblems(
  counts: QueryCounts,
  baseline: QueryCounts,
): string[] {
  const problems: string[] = [];

  for (const name of Object.keys(QUERY_PATTERNS)) {
    const now = counts[name] ?? {};
    const before = baseline[name] ?? {};

    for (const file of new Set([...Object.keys(now), ...Object.keys(before)])) {
      const found = now[file] ?? 0;
      const allowed = before[file] ?? 0;

      if (found > allowed) {
        problems.push(
          `query-indexes: ${file} has ${String(found)} ${name} filters, the baseline allows ${String(allowed)}; write the filter so an index can serve it (scripts/check-query-indexes.ts)`,
        );
      } else if (found < allowed) {
        problems.push(
          `query-indexes: ${file} has ${String(found)} ${name} filters, fewer than the baseline's ${String(allowed)}; lower it in ${BASELINE}`,
        );
      }
    }
  }

  return problems;
}

function moduleFiles(): ModuleTexts {
  const files: ModuleTexts = {};

  for (const file of readdirSync(MODULES)) {
    if (file.endsWith(".sql")) {
      files[file] = readFileSync(`${MODULES}/${file}`, "utf-8");
    }
  }

  return files;
}

/** Reads the repository and returns the problems; the caller prints them. */
export function checkQueryIndexes(): string[] {
  // SAFETY: query-index-baseline.json is this repo's own file of counts.
  const baseline = JSON.parse(readFileSync(BASELINE, "utf-8")) as QueryCounts;

  return queryIndexProblems(queryPatternCounts(moduleFiles()), baseline);
}

if (process.argv.includes("--print")) {
  console.log(
    `${JSON.stringify(queryPatternCounts(moduleFiles()), null, 2)}\n`,
  );
}
