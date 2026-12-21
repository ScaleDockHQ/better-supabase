import type {
  RestatedEntry,
  RestatedKind,
  ResolvedConfig,
} from "../config/index.ts";
import type { DefaultRead } from "../sql/index.ts";

import { registeredSubjectTypes, subjectsOf } from "../config/index.ts";
import {
  collectDefaultReads,
  renderBlocks,
  SQL_MODULES,
} from "../sql/index.ts";
import { withHeldRenders } from "./cache/memo-backend.ts";
import { blockConfigEntries } from "./gen/blocks.ts";
import { forgettingNewTexts } from "./schema-reader/index.ts";
import { withLayoutSession } from "./sql-layout.ts";
import { layoutFor } from "./sql/providers.ts";

interface Candidate {
  /** A block name, or a record type for `recordTypes` candidates. */
  readonly block: string;
  /** `blocks.<name>` entries and `recordTypes.<type>` entries. */
  readonly scope: "blocks" | "recordTypes";
  /** The keys under the entry, `["options", "a", "b"]`. */
  readonly keys: readonly (string | number)[];
}

/** The most renders a probe spends before it gives up and reports what it has. */
const MAX_RENDERS = 400;

/** An option nested deeper than this is data (steps, effects), not a default. */
const MAX_OPTION_DEPTH = 4;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** The block entry sections the probe takes out one entry at a time. */
const SECTIONS = [
  "permissions",
  "options",
  "hooks",
  "tables",
  "columns",
  "api",
] as const;

/** The `on.<type>` keys the render may infer from the schema. */
const ON_KEYS: ReadonlySet<string> = new Set(["links", "column", "table"]);

/** The record type keys the render may derive. */
const TYPE_KEYS: ReadonlySet<string> = new Set(["idType", "table", "cascade"]);

/** The key a config file writes for a resolved block key. */
const FILE_KEYS: Readonly<Record<string, string>> = { hooks: "callbacks" };

/** The leaf keys of `value`; arrays of entries yield one candidate per element. */
function leaves(
  value: unknown,
  keys: readonly (string | number)[],
): (readonly (string | number)[])[] {
  if (value === undefined) {
    return [];
  }

  // The foreign keys the render infers go whole: a part of them is no entry.
  if (isRecord(value) && keys.at(-1) !== "links") {
    return Object.entries(value).flatMap(([key, child]) =>
      leaves(child, [...keys, key]),
    );
  }

  if (Array.isArray(value) && keys.at(-1) === "sameTenant") {
    return [keys, ...value.map((_, index) => [...keys, index] as const)];
  }

  return [keys];
}

/**
 * Whether the entry at `keys` could equal what the block uses without it. A
 * hook that keeps its name, a table that keeps its logical name and a column
 * that keeps the default name may; the rest cost a render for nothing.
 */
function plausible(
  module: string,
  entry: object,
  keys: readonly (string | number)[],
): boolean {
  const [section, first, second] = keys;
  const value = valueAt(entry, keys);

  switch (String(section)) {
    case "hooks": {
      return first === "schema" ? value === "public" : value === second;
    }

    case "tables": {
      return (
        value === null ||
        (typeof value === "string" &&
          value.slice(value.lastIndexOf(".") + 1) === first)
      );
    }

    case "columns": {
      const spec = SQL_MODULES[module]?.names?.tables[String(first)];

      return (
        value === null ||
        (typeof value === "string" &&
          typeof second === "string" &&
          spec?.columns[second] === value)
      );
    }

    default: {
      return true;
    }
  }
}

function valueAt(value: unknown, keys: readonly (string | number)[]): unknown {
  let current = value;

  for (const key of keys) {
    if (!isRecord(current) && !Array.isArray(current)) {
      return undefined;
    }

    // SAFETY: a record or an array is indexed by the key the path names.
    current = (current as Record<string | number, unknown>)[key];
  }

  return current;
}

/** The candidates: scalar facts a block's or a record type's config may restate. */
function candidatesOf(config: ResolvedConfig): Candidate[] {
  const blocks = config.blockNames.flatMap((block) => {
    const entry = config.blocks[block];

    if (entry === undefined) {
      return [];
    }

    const own = SECTIONS.flatMap((section) => {
      // A default the project's `sql.api` filled in is not in the config file.
      if (section === "api" && entry.api === config.sql.blockDefaults?.api) {
        return [];
      }

      return leaves(entry[section], [section]).filter(
        (keys) =>
          plausible(entry.block ?? block, entry, keys) &&
          (section !== "options" ||
            keys.length <= MAX_OPTION_DEPTH ||
            keys.includes("sameTenant")),
      );
    });

    const bound = leaves(entry.on, ["on"]).filter((keys) =>
      ON_KEYS.has(String(keys.at(-1))),
    );

    return [...own, ...bound].map((keys) => ({
      block,
      scope: "blocks" as const,
      keys,
    }));
  });

  // A record type a block registers comes from the block's entry, and no
  // config file can write it: its keys are no entries.
  const registered = registeredSubjectTypes(config.blockNames, config.blocks);

  const types = Object.keys(config.subjects)
    .filter((type) => !registered.has(type))
    .flatMap((type) =>
      leaves(config.subjects[type], [])
        .filter((keys) => TYPE_KEYS.has(String(keys.at(-1))))
        .map((keys) => ({ block: type, scope: "recordTypes" as const, keys })),
    );

  // The entries that most often equal a default go first, so the render cap
  // spends its renders on them before the options.
  const rank = (candidate: Candidate): number =>
    candidate.keys[0] === "options"
      ? 2
      : candidate.keys[0] === "permissions"
        ? 1
        : 0;

  return [...blocks, ...types].toSorted((a, b) => rank(a) - rank(b));
}

/** `value` without the entry at `keys`; empty parents are left alone. */
function without(value: unknown, keys: readonly (string | number)[]): unknown {
  const [head, ...rest] = keys;

  if (head === undefined) {
    return value;
  }

  if (Array.isArray(value) && typeof head === "number") {
    const list: unknown[] = value;

    return rest.length === 0
      ? list.filter((_, index) => index !== head)
      : list.map((child, index) =>
          index === head ? without(child, rest) : child,
        );
  }

  if (isRecord(value)) {
    if (rest.length === 0) {
      return Object.fromEntries(
        Object.entries(value).filter(([key]) => key !== head),
      );
    }

    return Object.fromEntries(
      Object.entries(value).map(([key, child]) => [
        key,
        key === head ? without(child, rest) : child,
      ]),
    );
  }

  return value;
}

/** `config` with every candidate in `removed` taken out of its entry. */
function patched(
  config: ResolvedConfig,
  removed: readonly Candidate[],
): ResolvedConfig {
  // Array elements go from the highest index first, so the rest stay valid.
  const order = (a: Candidate, b: Candidate): number => {
    const left = a.keys.at(-1);
    const right = b.keys.at(-1);

    return typeof left === "number" && typeof right === "number"
      ? right - left
      : 0;
  };

  const patch = <T extends object>(
    scope: Candidate["scope"],
    name: string,
    entry: T,
  ): T => {
    let result: unknown = entry;

    for (const candidate of removed
      .filter((each) => each.scope === scope && each.block === name)
      .toSorted(order)) {
      result = without(result, candidate.keys);
    }

    // SAFETY: `without` only drops keys, so the entry keeps its shape.
    return result as T;
  };

  // A block without `api` takes the project's `sql.api`, as resolving the
  // config file would give it.
  const fallbackApi = config.sql.blockDefaults?.api;

  const blocks = Object.fromEntries(
    Object.entries(config.blocks).map(([name, entry]) => {
      if (entry === undefined) {
        return [name, entry];
      }

      const result = patch("blocks", name, entry);

      return [
        name,
        result.api === undefined && fallbackApi !== undefined
          ? { ...result, api: fallbackApi }
          : result,
      ];
    }),
  );

  // The record types a block registers were resolved from its entry, so a
  // removal from the entry resolves them again: without it, a permission key
  // the subjects read would stay in the render and the entry look restated.
  const rederived = Object.fromEntries(
    [
      ...new Set(
        removed
          .filter((each) => each.scope === "blocks")
          .map((each) => each.block),
      ),
    ].flatMap((name) =>
      Object.entries(
        subjectsOf(
          name,
          blocks,
          config.sql.tenantColumn,
          config.authorization?.actionKeys,
        ),
      ).filter(([type]) => Object.hasOwn(config.subjects, type)),
    ),
  );

  return {
    ...config,
    blocks,
    instances: Object.fromEntries(
      Object.entries(config.instances).map(([name, instance]) => [
        name,
        { ...instance, config: patch("blocks", name, instance.config) },
      ]),
    ),
    subjects: Object.fromEntries(
      Object.entries(config.subjects).map(([type, entry]) => [
        type,
        patch("recordTypes", type, rederived[type] ?? entry),
      ]),
    ),
  };
}

/** The key the generated block config takes among the rendered files. */
const BLOCK_CONFIG = "\0block-config";

/**
 * The module files the config renders, and the block config `gen` writes for
 * it: an entry such as `api: false` can leave the SQL alone and still change
 * the generated config. `defaults` gets the entries the render read through an
 * accessor with a fallback.
 */
async function renderOf(
  config: ResolvedConfig,
  readSetsFrom: ResolvedConfig,
  defaults?: DefaultRead[],
): Promise<ReadonlyMap<string, string>> {
  // Trials change block and record defaults, never the project's read-set
  // modules. Their imports belong to the original config for this run.
  const layout = await layoutFor(config, {}, config.blockNames, readSetsFrom);

  const { value: files, reads } = collectDefaultReads(() =>
    renderBlocks(config.blockNames, layout),
  );

  defaults?.push(...reads);

  return new Map([
    ...files.map((file) => [file.path, file.contents] as const),
    [BLOCK_CONFIG, JSON.stringify(blockConfigEntries(config))],
  ]);
}

const sameRender = (
  a: ReadonlyMap<string, string>,
  b: ReadonlyMap<string, string>,
): boolean =>
  a.size === b.size && [...a].every(([path, text]) => b.get(path) === text);

const kindOf = (candidate: Candidate): RestatedKind => {
  if (candidate.scope === "recordTypes") {
    return "recordType";
  }

  switch (String(candidate.keys[0])) {
    case "permissions": {
      return "permission";
    }

    case "hooks": {
      return "hook";
    }

    case "tables": {
      return "table";
    }

    case "columns": {
      return "column";
    }

    case "api": {
      return "api";
    }

    case "on": {
      return "binding";
    }

    default: {
      return "option";
    }
  }
};

const pathOf = (candidate: Candidate): string =>
  candidate.keys.reduce<string>(
    (path, key, index) =>
      typeof key === "number"
        ? `${path}[${String(key)}]`
        : `${path}.${index === 0 && candidate.scope === "blocks" ? (FILE_KEYS[key] ?? key) : key}`,
    `${candidate.scope}.${candidate.block}`,
  );

const reasonOf = (candidate: Candidate): string => {
  if (candidate.scope === "recordTypes") {
    return "is the value the block derives without it";
  }

  switch (String(candidate.keys[0])) {
    case "on": {
      return "is the one the schema's foreign keys give";
    }

    case "permissions": {
      return "names the key the block would use anyway";
    }

    case "hooks": {
      return "names the hook function the block looks up anyway";
    }

    case "tables":
    case "columns": {
      return "names the table or column the catalog gives without it";
    }

    case "api": {
      return "equals the exposure the block gets without it";
    }

    default: {
      return candidate.keys.at(-1) === "sameTenant" ||
        typeof candidate.keys.at(-1) === "number"
        ? "equals the entry the block derives from the schema"
        : "equals the option's default";
    }
  }
};

/** What stops the probe early: a time budget and a number of trial renders. */
export interface ProbeLimits {
  /** Stop after this much time; unset, the probe has no time limit. */
  readonly budgetMs?: number;
  /** Stop after this many trial renders; `MAX_RENDERS` when unset. */
  readonly maxRenders?: number;
}

/** The entries the probe found, and how far it got. */
export interface RestatedProbe {
  readonly entries: RestatedEntry[];
  /** The entries it decided, restated or not. */
  readonly settled: number;
  /** The entries it could remove. */
  readonly total: number;
  /** The trial renders it ran, after the first render of the config. */
  readonly trials: number;
  /** How long the first render of the config took. */
  readonly baseMs: number;
  /** How long the probe ran. */
  readonly elapsedMs: number;
  /** The limit that stopped it before it decided every entry. */
  readonly stopped?: "time" | "renders";
  /**
   * How many entries the first render already placed: equal to the fallback
   * every module read them with, different from one of them, or read without
   * one (`unknown`, decided by a trial render each).
   */
  readonly verdicts: Readonly<Record<Verdict, number>>;
}

/**
 * What the first render tells about an entry: every module that read it named a
 * fallback equal to it (`equal`), one named another (`differs`), or none named
 * one (`unknown`).
 */
export type Verdict = "equal" | "differs" | "unknown";

/**
 * The verdict of each candidate from the reads the first render made through an
 * accessor with a fallback. Only an option or a permission key a module reads
 * that way gets one; the rest are `unknown`.
 */
function verdictsOf(
  candidates: readonly Candidate[],
  reads: readonly DefaultRead[],
): Verdict[] {
  const same = new Map<string, boolean>();

  for (const read of reads) {
    same.set(read.path, (same.get(read.path) ?? true) && read.same);
  }

  return candidates.map((candidate) => {
    const kind = kindOf(candidate);

    const seen =
      (kind === "option" || kind === "permission") &&
      candidate.keys.length === 2
        ? same.get(pathOf(candidate))
        : undefined;

    if (seen === undefined) {
      return "unknown";
    }

    return seen ? "equal" : "differs";
  });
}

/**
 * The `permissions` and `options` entries of the installed blocks that equal
 * their default, found so that a render without all of them together gives the
 * same files. An entry every module reads with a fallback is decided by that
 * fallback: one that differs is no finding, and the ones that equal it are
 * confirmed with one render without all of them. The other entries are tried
 * one at a time after those. The probe stops after a fixed number of trial
 * renders and reports what it found. `budgetMs` also stops it after that much
 * time, so doctor stays fast on a large project.
 */
export async function probeRestated(
  config: ResolvedConfig,
  options: ProbeLimits = {},
): Promise<RestatedEntry[]> {
  return (await probeRestatedReport(config, options)).entries;
}

/** `probeRestated` with how far the probe got and which limit stopped it. */
export async function probeRestatedReport(
  config: ResolvedConfig,
  options: ProbeLimits = {},
): Promise<RestatedProbe> {
  return withLayoutSession(() =>
    withHeldRenders(() => probeWithin(config, options)),
  );
}

async function probeWithin(
  config: ResolvedConfig,
  { budgetMs, maxRenders = MAX_RENDERS }: ProbeLimits,
): Promise<RestatedProbe> {
  const started = Date.now();
  const deadline = budgetMs === undefined ? undefined : started + budgetMs;
  const candidates = candidatesOf(config);
  const reads: DefaultRead[] = [];
  const base = await renderOf(config, config, reads);
  const baseMs = Date.now() - started;
  const verdicts = verdictsOf(candidates, reads);
  const equal = candidates.filter((_, index) => verdicts[index] === "equal");

  const unknown = candidates.filter(
    (_, index) => verdicts[index] === "unknown",
  );

  const found: Candidate[] = [];
  let renders = 0;
  // An entry that differs from its fallback is decided by the first render.
  let settled = candidates.length - equal.length - unknown.length;
  let stopped: RestatedProbe["stopped"];

  // The deadline counts the first render too, so a config whose first render
  // takes the whole budget runs no trial and says so.
  const spent = (): boolean => {
    if (renders >= maxRenders) {
      stopped = "renders";
    } else if (deadline !== undefined && Date.now() > deadline) {
      stopped = "time";
    }

    return stopped !== undefined;
  };

  // A render without the entries found so far and `removed` gives the same
  // files. The held renders make a trial render again only the modules whose
  // reads the removal changed. A removal the render refuses (a column without
  // its table) changes the files.
  const same = async (removed: readonly Candidate[]): Promise<boolean> => {
    renders += 1;

    try {
      const trial = patched(config, [...found, ...removed]);

      // A trial's module texts are read for this render only.
      return sameRender(
        base,
        await forgettingNewTexts(() => renderOf(trial, config)),
      );
    } catch {
      return false;
    }
  };

  // The entries equal to their fallback go in one render. When that render
  // differs, a search by halves finds the first entry that makes it differ,
  // keeps the ones before it, and goes on after it with a group as long as
  // the run it just kept.
  let at = 0;
  let size = equal.length;

  while (at < equal.length && !spent()) {
    const start = at;
    let end = Math.min(equal.length, at + size);
    const group = equal.slice(at, end);

    if (await same(group)) {
      found.push(...group);
      settled += group.length;
      at = end;
      size *= 2;
      continue;
    }

    while (end - at > 1 && !spent()) {
      const half = equal.slice(at, at + Math.floor((end - at) / 2));

      if (await same(half)) {
        found.push(...half);
        settled += half.length;
        at += half.length;
      } else {
        end = at + half.length;
      }
    }

    if (stopped !== undefined) {
      break;
    }

    // The last render that differed removed the entries found so far and this
    // one, as a trial of it alone would.
    at += 1;
    settled += 1;
    size = Math.max(1, at - 1 - start);
  }

  // Then one trial per entry no fallback decided, with the entries found so
  // far removed too, so every entry it reports can go at once.
  for (const candidate of stopped === undefined ? unknown : []) {
    if (spent()) {
      break;
    }

    if (await same([candidate])) {
      found.push(candidate);
    }

    settled += 1;
  }

  const order = new Map(
    candidates.map((candidate, index) => [candidate, index]),
  );

  const entries = found
    .toSorted((a, b) => (order.get(a) ?? 0) - (order.get(b) ?? 0))
    .map((candidate) => ({
      kind: kindOf(candidate),
      path: pathOf(candidate),
      reason: reasonOf(candidate),
      value: undefined,
    }));

  return {
    // An element of an array that goes whole is not reported again.
    entries: entries.filter(
      (entry) =>
        !entries.some(
          (other) => other !== entry && entry.path.startsWith(`${other.path}[`),
        ),
    ),
    settled,
    total: candidates.length,
    trials: renders,
    baseMs,
    elapsedMs: Date.now() - started,
    ...(stopped === undefined ? {} : { stopped }),
    verdicts: {
      equal: equal.length,
      differs: candidates.length - equal.length - unknown.length,
      unknown: unknown.length,
    },
  };
}

/**
 * `structural` entries, then the probed ones whose path they do not name. An
 * identity mapping of an optional column stays only when the probe rendered the
 * same files without it: the mapping turns on the column where the render would
 * not find it otherwise.
 */
export function mergeRestated(
  structural: readonly RestatedEntry[],
  probed: readonly RestatedEntry[],
): RestatedEntry[] {
  const confirmed = new Set(probed.map((entry) => entry.path));

  const kept = structural.filter(
    (entry) => entry.kind !== "identity" || confirmed.has(entry.path),
  );

  const named = new Set(kept.map((entry) => entry.path));

  return [...kept, ...probed.filter((entry) => !named.has(entry.path))];
}
