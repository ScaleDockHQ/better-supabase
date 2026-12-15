// The block map (`docs/agents/block-map.generated.json`, written by
// `scripts/build-block-map.ts`) and the pure lookups `pnpm block:prove` and
// `pnpm check` make on it. Nothing here imports the library, so reading the
// map costs a file read.
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import * as v from "valibot";

export const BLOCK_MAP_PATH = "docs/agents/block-map.generated.json";

/**
 * Where each list's paths start, so the file stays small. A source ending in
 * `/` stands for every file under that folder.
 */
export const ROOTS = {
  sources: "packages/better-supabase/src/",
  golden: "packages/better-supabase/",
  unit: "packages/better-supabase/",
  integration: "packages/better-supabase/",
  pgtap: "supabase/tests/database/",
  docs: "apps/docs/content/docs/(blocks)/blocks/",
  examples: "apps/examples/",
} as const;

/** The evidence of one block or SQL module, with paths under `ROOTS`. */
export interface BlockEntry {
  readonly name: string;
  /** The manifest that installs this module, when it is not one itself. */
  readonly block: string | null;
  /** The SQL modules the entry installs; empty for a block without SQL. */
  readonly modules: readonly string[];
  readonly sources: readonly string[];
  readonly golden: readonly string[];
  readonly unit: readonly string[];
  readonly pgtap: readonly string[];
  readonly integration: readonly string[];
  readonly docs: string | null;
  readonly examples: readonly string[];
}

export interface BlockMapCounts {
  readonly entries: number;
  readonly withGolden: number;
  readonly withPgtap: number;
  readonly withoutPgtap: number;
  readonly withIntegration: number;
  readonly withoutIntegration: number;
  readonly unownedUnit: number;
  readonly unownedPgtap: number;
  readonly unownedIntegration: number;
}

export interface BlockMap {
  readonly about: string;
  readonly roots: typeof ROOTS;
  readonly counts: BlockMapCounts;
  readonly blocks: readonly BlockEntry[];
}

/** The map, one entry per line, so `rg <name>` on the file shows one block. */
export function formatBlockMap(map: BlockMap): string {
  const entries = map.blocks.map((entry) => `    ${JSON.stringify(entry)}`);

  return [
    "{",
    `  "about": ${JSON.stringify(map.about)},`,
    `  "roots": ${JSON.stringify(map.roots)},`,
    `  "counts": ${JSON.stringify(map.counts)},`,
    '  "blocks": [',
    entries.join(",\n"),
    "  ]",
    "}",
    "",
  ].join("\n");
}

const paths = v.array(v.string());

const mapSchema = v.object({
  about: v.string(),
  counts: v.object({
    entries: v.number(),
    withGolden: v.number(),
    withPgtap: v.number(),
    withoutPgtap: v.number(),
    withIntegration: v.number(),
    withoutIntegration: v.number(),
    unownedUnit: v.number(),
    unownedPgtap: v.number(),
    unownedIntegration: v.number(),
  }),
  blocks: v.array(
    v.object({
      name: v.string(),
      block: v.nullable(v.string()),
      modules: paths,
      sources: paths,
      golden: paths,
      unit: paths,
      pgtap: paths,
      integration: paths,
      docs: v.nullable(v.string()),
      examples: paths,
    }),
  ),
});

/** Parses the map file, or throws with the command that writes it. */
export function parseBlockMap(text: string): BlockMap {
  const parsed = v.safeParse(mapSchema, JSON.parse(text));

  if (!parsed.success) {
    throw new Error(
      `${BLOCK_MAP_PATH} is not a block map; run \`pnpm regen block-map\`.`,
    );
  }

  return { ...parsed.output, roots: ROOTS };
}

/** The map of the checkout at `root`, or undefined when it has none. */
export function readBlockMap(root: string): BlockMap | undefined {
  const file = join(root, BLOCK_MAP_PATH);

  return existsSync(file)
    ? parseBlockMap(readFileSync(file, "utf-8"))
    : undefined;
}

/** Edit distance, for the names closest to a mistyped one. */
function distance(a: string, b: string): number {
  let previous = Array.from({ length: b.length + 1 }, (_, index) => index);

  for (let i = 1; i <= a.length; i += 1) {
    const current = [i];

    for (let j = 1; j <= b.length; j += 1) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;

      current.push(
        Math.min(
          (previous[j] ?? 0) + 1,
          (current[j - 1] ?? 0) + 1,
          (previous[j - 1] ?? 0) + cost,
        ),
      );
    }

    previous = current;
  }

  return previous[b.length] ?? 0;
}

/**
 * Up to five entry names near `name`: those that contain it or that it
 * contains, then those within three edits, nearest first.
 */
export function closestNames(map: BlockMap, name: string): readonly string[] {
  const wanted = name.toLowerCase();

  return map.blocks
    .map((entry) => ({
      name: entry.name,
      score:
        entry.name.includes(wanted) || wanted.includes(entry.name)
          ? 0
          : distance(entry.name, wanted),
    }))
    .filter((each) => each.score <= 3)
    .toSorted((a, b) => a.score - b.score || a.name.localeCompare(b.name))
    .slice(0, 5)
    .map((each) => each.name);
}

export type Lookup =
  | { readonly found: true; readonly entry: BlockEntry }
  | { readonly found: false; readonly closest: readonly string[] };

export function findBlock(map: BlockMap, name: string): Lookup {
  const entry = map.blocks.find((each) => each.name === name);

  return entry === undefined
    ? { found: false, closest: closestNames(map, name) }
    : { found: true, entry };
}

type PathKind = "sources" | "golden" | "unit" | "integration" | "pgtap";

/** An entry's paths of one kind, relative to the repo root. */
export const repoPaths = (
  entry: BlockEntry,
  kind: PathKind,
): readonly string[] => entry[kind].map((path) => `${ROOTS[kind]}${path}`);

/** The files and folders whose change makes an entry's proof stale. */
export const provedPaths = (entry: BlockEntry): readonly string[] =>
  (["sources", "golden", "unit", "pgtap", "integration"] as const).flatMap(
    (kind) => repoPaths(entry, kind),
  );

/** Whether `file` is one of `paths` or under one that ends in `/`. */
const covers = (paths: readonly string[], file: string): boolean =>
  paths.some((path) =>
    path.endsWith("/") ? file.startsWith(path) : file === path,
  );

export interface ChangedSelection {
  readonly entries: readonly BlockEntry[];
  /** Changed library SQL and block files that no entry owns (shared code). */
  readonly shared: readonly string[];
}

const BLOCK_CODE =
  /^packages\/better-supabase\/src\/(?:sql|blocks)\/|^supabase\/tests\/database\//;

/**
 * The entries a change reaches. A module's own entry wins over the block that
 * installs it, so a change to `outbox.ts` proves `outbox` once.
 */
export function blocksTouchedBy(
  map: BlockMap,
  files: readonly string[],
): ChangedSelection {
  const touched = map.blocks.filter((entry) =>
    files.some((file) => covers(provedPaths(entry), file)),
  );

  const owned = touched.flatMap((entry) => provedPaths(entry));

  return {
    entries: touched,
    shared: files.filter(
      (file) => BLOCK_CODE.test(file) && !covers(owned, file),
    ),
  };
}

export type StepKind = "unit" | "golden" | "pgtap" | "integration";

export const STEP_KINDS: readonly StepKind[] = [
  "unit",
  "golden",
  "pgtap",
  "integration",
];

export interface StepResult {
  readonly kind: StepKind;
  /**
   * `none`: the entries have no such evidence. `not-run`: the evidence exists
   * but this run did not produce it (`--no-db`).
   */
  readonly status: "passed" | "failed" | "none" | "not-run";
  readonly files: number;
  readonly passed: number;
  readonly failed: number;
  readonly skipped: number;
  readonly seconds: number;
  readonly command: string | null;
  readonly note?: string;
}

export interface ProveReport {
  readonly blocks: readonly string[];
  readonly ok: boolean;
  readonly seconds: number;
  readonly steps: readonly StepResult[];
}

const plural = (count: number, word: string): string =>
  `${String(count)} ${word}${count === 1 ? "" : "s"}`;

function stepLine(step: StepResult): string {
  switch (step.status) {
    case "none": {
      return `- ${step.kind}: none exists for this block`;
    }

    case "not-run": {
      return `- ${step.kind}: NOT PRODUCED (${plural(step.files, "file")}; ${step.note ?? "not run"})`;
    }

    case "passed":
    case "failed": {
      const skipped =
        step.skipped > 0 ? `, ${String(step.skipped)} skipped` : "";

      const result = `${String(step.passed)} passed, ${String(step.failed)} failed${skipped}`;

      const note = step.note === undefined ? "" : `; ${step.note}`;

      return `- ${step.kind}: ${step.status === "passed" ? "passed" : "FAILED"}, ${plural(step.files, "file")}, ${result} (${step.seconds.toFixed(1)} s)${note}`;
    }

    default: {
      const exhaustive: never = step.status;

      return exhaustive;
    }
  }
}

const FIXTURE_DIR = "supabase/schemas/_better_supabase/";

/**
 * The entries whose SQL emitters `changed` touches while none of their modules'
 * fixture files changed: the stack installs `supabase/schemas`, so its pgTAP
 * run proves the committed SQL, not the changed emitter.
 */
export function staleFixtureEntries(
  entries: readonly BlockEntry[],
  changed: readonly string[],
): readonly string[] {
  const fixtureChanged = (module: string): boolean =>
    changed.some(
      (file) =>
        file.startsWith(FIXTURE_DIR) &&
        file.endsWith(`_${module.replaceAll("-", "_")}.sql`),
    );

  return entries
    .filter(
      (entry) =>
        repoPaths(entry, "sources").some(
          (source) =>
            source.startsWith(`${ROOTS.sources}sql/`) &&
            changed.includes(source),
        ) && !entry.modules.some(fixtureChanged),
    )
    .map((entry) => entry.name);
}

/** The summary an agent pastes into a pull request. */
export function formatSummary(report: ProveReport): string {
  const ran = report.steps.filter(
    (step) => step.status === "passed" || step.status === "failed",
  );

  const verdict = report.ok ? "passed" : "FAILED";

  return [
    `block:prove ${report.blocks.join(", ")}: ${verdict}, ${plural(ran.length, "step")} ran in ${report.seconds.toFixed(1)} s`,
    ...report.steps.map(stepLine),
  ].join("\n");
}
