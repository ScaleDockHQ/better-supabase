/**
 * Moves the catalog's Next.js pins (`next`, `@next/env`, `@next/playwright`) to
 * the newest stable release that is older than `minimumReleaseAge`, for the
 * nightly "Next.js latest" workflow. The workspace overrides `next` with the
 * catalog entry, so `pnpm add next@latest` in one workspace would not move the
 * others.
 *
 * Node scripts/next-latest.ts
 */
import { readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import * as v from "valibot";

const WORKSPACE = resolve(import.meta.dirname, "../pnpm-workspace.yaml");
const REGISTRY = "https://registry.npmjs.org/next";
const STABLE = /^(\d+)\.(\d+)\.(\d+)$/u;

const Packument = v.object({
  "dist-tags": v.object({ latest: v.string() }),
  time: v.record(v.string(), v.string()),
});

function parts(version: string): readonly number[] | undefined {
  const match = STABLE.exec(version);

  return match ? match.slice(1).map(Number) : undefined;
}

function compare(left: readonly number[], right: readonly number[]): number {
  for (const [index, value] of left.entries()) {
    const other = right[index] ?? 0;

    if (value !== other) {
      return value - other;
    }
  }

  return 0;
}

/**
 * The highest stable release up to `latest` that was published at least
 * `ageMinutes` before `now`, or `undefined` when there is none. Prereleases and
 * the registry's `created` and `modified` entries are skipped.
 */
export function newestRelease(
  times: Readonly<Record<string, string>>,
  latest: string,
  now: number,
  ageMinutes: number,
): string | undefined {
  const ceiling = parts(latest);
  const cutoff = now - ageMinutes * 60_000;
  let best: { version: string; parts: readonly number[] } | undefined;

  for (const [version, published] of Object.entries(times)) {
    const own = parts(version);

    if (
      own !== undefined &&
      Date.parse(published) <= cutoff &&
      (ceiling === undefined || compare(own, ceiling) <= 0) &&
      (best === undefined || compare(own, best.parts) > 0)
    ) {
      best = { version, parts: own };
    }
  }

  return best?.version;
}

/** `minimumReleaseAge` in minutes, or 0 when the workspace sets none. */
export function minimumReleaseAge(workspace: string): number {
  const match = /^minimumReleaseAge: (\d+)$/mu.exec(workspace);

  return match?.[1] === undefined ? 0 : Number(match[1]);
}

// A pin is a bare version; the `next: "catalog:"` override is quoted.
const PINS = [
  ['"@next/env"', /^( {2}"@next\/env": )\d.*$/mu],
  ['"@next/playwright"', /^( {2}"@next\/playwright": )\d.*$/mu],
  ["next", /^( {2}next: )\d.*$/mu],
] as const;

/** The workspace file with the three default catalog pins at `version`. */
export function withNextPins(workspace: string, version: string): string {
  let next = workspace;

  for (const [name, pattern] of PINS) {
    if (!pattern.test(next)) {
      throw new Error(`pnpm-workspace.yaml has no catalog pin for ${name}`);
    }

    next = next.replace(pattern, `$1${version}`);
  }

  return next;
}

async function main(): Promise<void> {
  const response = await fetch(REGISTRY);

  if (!response.ok) {
    throw new Error(`${REGISTRY} answered ${String(response.status)}`);
  }

  const packument = v.parse(Packument, await response.json());
  const workspace = await readFile(WORKSPACE, "utf-8");

  const version = newestRelease(
    packument.time,
    packument["dist-tags"].latest,
    Date.now(),
    minimumReleaseAge(workspace),
  );

  if (version === undefined) {
    throw new Error("No Next.js release is older than minimumReleaseAge.");
  }

  await writeFile(WORKSPACE, withNextPins(workspace, version));
  console.log(`Next.js ${version}`);
}

if (import.meta.main) {
  await main();
}
