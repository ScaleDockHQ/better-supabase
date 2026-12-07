import type { AdvisorCategory, AdvisorSource, Lint } from "./advisors.ts";
import type {
  DoctorContext,
  FindingInput,
  Rule,
  Severity,
  SqlObject,
} from "./rules.ts";

import { errorText } from "../core/errors.ts";
import { coversKey, soleCoverOf } from "./fk-cover.ts";
import { catalogOf } from "./shared.ts";

/**
 * One request per advisor category, shared by the advisor rules and the rules
 * that defer to them.
 */
const fetched = new WeakMap<
  AdvisorSource,
  Map<AdvisorCategory, Promise<readonly Lint[]>>
>();

function lintsOf(
  advisors: AdvisorSource,
  category: AdvisorCategory,
): Promise<readonly Lint[]> {
  let byCategory = fetched.get(advisors);

  if (!byCategory) {
    byCategory = new Map();
    fetched.set(advisors, byCategory);
  }

  let lints = byCategory.get(category);

  if (!lints) {
    lints = advisors.lints(category);
    byCategory.set(category, lints);
  }

  return lints;
}

/** `metadata.<key>` of a lint as a string, when it is one. */
const metaText = (lint: Lint, key: string): string | undefined => {
  const value = lint.metadata?.[key];

  return typeof value === "string" ? value : undefined;
};

/**
 * The index `unused_index` names: its cache key is
 * `unused_index_<schema>_<table>_<index>`.
 */
function unusedIndexName(lint: Lint): string | undefined {
  const schema = metaText(lint, "schema");
  const table = metaText(lint, "name");
  const prefix = `unused_index_${schema ?? ""}_${table ?? ""}_`;

  return schema !== undefined &&
    table !== undefined &&
    lint.cache_key.startsWith(prefix)
    ? lint.cache_key.slice(prefix.length)
    : undefined;
}

/** The indexes that back an exclusion constraint, as `schema.index`. */
async function exclusionIndexes(
  context: DoctorContext,
): Promise<ReadonlySet<string>> {
  const db = context.database;

  if (!db || "skipped" in db) {
    return new Set();
  }

  try {
    const rows = await db.query<{ schema: string; name: string }>(
      `select n.nspname as schema, i.relname as name
from pg_catalog.pg_constraint c
join pg_catalog.pg_class i on i.oid = c.conindid
join pg_catalog.pg_namespace n on n.oid = i.relnamespace
where c.contype = 'x'`,
    );

    return new Set(rows.map((row) => `${row.schema}.${row.name}`));
  } catch {
    return new Set();
  }
}

/**
 * Splinter's `unindexed_foreign_keys` (0001) and `unused_index` (0005), with
 * the corrections splinter at the pinned commit lacks. Workaround for
 * supabase/splinter#221 (fix in #223): 0001 compares a composite key with an
 * index column by column in order and counts any partial index. Workaround for
 * supabase/splinter#222 (fix in #224): 0005 reports an index that is the only
 * cover of a foreign key, or that backs an exclusion constraint. Remove a
 * correction when a pinned splinter release has its fix.
 *
 * - 0001 is dropped when an index covers the key's columns as a set, with a
 *   partial index counting only when its `where` skips null keys. The keys 0001
 *   misses because it counts any partial index are left to BS216, which reports
 *   per key.
 * - 0005 is dropped for an index whose removal would leave a foreign key without
 *   an index, and for an index behind an exclusion constraint (only known when
 *   doctor has the database).
 */
export async function correctLints(
  context: DoctorContext,
  lints: readonly Lint[],
): Promise<Lint[]> {
  const relevant = lints.some(
    (lint) =>
      lint.name === "unindexed_foreign_keys" || lint.name === "unused_index",
  );

  if (!relevant) {
    return [...lints];
  }

  const tables = new Map(
    catalogOf(context).tables.map((table) => [
      `${table.schema}.${table.name}`,
      table,
    ]),
  );

  const exclusion = lints.some((lint) => lint.name === "unused_index")
    ? await exclusionIndexes(context)
    : new Set<string>();

  return lints.filter((lint) => {
    const schema = metaText(lint, "schema");
    const table = tables.get(`${schema ?? ""}.${metaText(lint, "name") ?? ""}`);

    if (lint.name === "unindexed_foreign_keys") {
      const key = table?.foreignKeys.find(
        (entry) => entry.name === metaText(lint, "fkey_name"),
      );

      return !(
        table !== undefined &&
        key !== undefined &&
        table.indexes.some((index) => coversKey(index, key.columns))
      );
    }

    if (lint.name === "unused_index") {
      const index = unusedIndexName(lint);

      if (index === undefined) {
        return true;
      }

      if (exclusion.has(`${schema ?? ""}.${index}`)) {
        return false;
      }

      return table === undefined || soleCoverOf(table, index).length === 0;
    }

    return true;
  });
}

const ADVISOR_SEVERITY: Record<Lint["level"], Severity> = {
  ERROR: "error",
  WARN: "warning",
  INFO: "info",
};

function lintObject(lint: Lint): SqlObject | undefined {
  const { schema, name, type } = lint.metadata ?? {};

  if (typeof schema !== "string" || typeof name !== "string") {
    return undefined;
  }

  if (type === "table" || type === "view") {
    return { kind: "table", schema, name };
  }

  if (type === "function") {
    return { kind: "function", schema, name };
  }

  return undefined;
}

function lintFinding(lint: Lint): FindingInput {
  const object = lintObject(lint);

  return {
    // oxlint-disable-next-line typescript/no-unnecessary-condition -- splinter can add levels this map does not know.
    severity: ADVISOR_SEVERITY[lint.level] ?? "warning",
    title: lint.title,
    message: `${lint.detail.replaceAll("\\`", "`")} [${lint.name}]`,
    target: object ? `${object.schema}.${object.name}` : lint.cache_key,
    help: lint.remediation,
    ...(object ? { object } : {}),
  };
}

/**
 * A rule that reports one category of Supabase's advisors (splinter) as
 * findings.
 */
export function advisorRule(
  code: string,
  category: AdvisorCategory,
  title: string,
  description: string,
): Rule {
  return {
    code,
    severity: "warning",
    title,
    description,
    async check(context) {
      const { advisors } = context;

      if (!advisors) {
        return [];
      }

      if ("skipped" in advisors) {
        return [
          {
            severity: "info",
            message: `Skipped the ${category} advisor: ${advisors.skipped}`,
          },
        ];
      }

      try {
        const lints = await lintsOf(advisors, category);

        return (await correctLints(context, lints)).map(lintFinding);
      } catch (cause) {
        return [
          {
            message: `The ${category} advisor could not run (${advisors.describe}): ${errorText(cause)}`,
          },
        ];
      }
    },
  };
}

/** The performance advisor rule the duplicate rules defer to. */
const PERFORMANCE_ADVISOR = "BS200";

/**
 * The tables splinter reports `lint` for (`schema.table`), or for
 * `unindexed_foreign_keys` the keys (`schema.table.key`, `schema.table.*` when
 * the lint doesn't name the key), after `correctLints`, when the performance
 * advisor runs in this run and its lints loaded. A rule that repeats the lint
 * (BS207, BS216) drops its findings for these tables; with `undefined` (no
 * advisors, a saved snapshot, an advisor error, or BS200 not in the run) it
 * reports them itself.
 */
export async function splinterTables(
  context: DoctorContext,
  lint: string,
): Promise<ReadonlySet<string> | undefined> {
  const { advisors } = context;

  if (!advisors || "skipped" in advisors) {
    return undefined;
  }

  if (!context.codes?.includes(PERFORMANCE_ADVISOR)) {
    return undefined;
  }

  let lints: readonly Lint[];

  try {
    lints = await correctLints(context, await lintsOf(advisors, "performance"));
  } catch {
    return undefined;
  }

  if (lint === "unindexed_foreign_keys") {
    return new Set(
      lints.flatMap((entry) => {
        const key = metaText(entry, "fkey_name");
        const object = lintObject(entry);

        // A lint without the key's name covers the whole table.
        return entry.name === lint && object
          ? [`${object.schema}.${object.name}.${key ?? "*"}`]
          : [];
      }),
    );
  }

  return new Set(
    lints.flatMap((entry) => {
      if (entry.name !== lint) {
        return [];
      }

      const object = lintObject(entry);

      return object ? [`${object.schema}.${object.name}`] : [];
    }),
  );
}
