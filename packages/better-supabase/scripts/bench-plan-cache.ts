/**
 * Measures the in-stack plan cache (ADR 1317) on a running local stack: a cold
 * `db diff` plan with the cache on, a warm hit, a plan without the cache, and
 * the target fingerprint alone, each the median of `--runs` runs.
 *
 * Run this file with `node`, `--db-url <url>` and `--runs 5` from the
 * repository root, against a stack you started yourself and reset, so the stack
 * holds the schema the files declare.
 *
 * It plans `supabase/schemas/**\/*.sql` of the current directory, writes the
 * cache into a temporary folder and changes nothing in the database.
 * `--assumed-schema` and `--assumed-queue`, each repeatable, plan with that
 * `sql.assumed` scope (ADR 1318).
 */
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";

import {
  createPlanStore,
  planToolVersions,
} from "../src/cli/cache/plan-store.ts";
import { targetFingerprint } from "../src/cli/cache/target-fingerprint.ts";
import { connect } from "../src/cli/db.ts";
import { inStackDiff } from "../src/cli/in-stack-diff.ts";
import { schemaPaths } from "../src/cli/supabase-config.ts";

const { values } = parseArgs({
  options: {
    "db-url": { type: "string" },
    runs: { type: "string", default: "5" },
    "assumed-schema": { type: "string", multiple: true, default: [] },
    "assumed-queue": { type: "string", multiple: true, default: [] },
  },
});

const assumed = {
  schemas: values["assumed-schema"],
  queues: values["assumed-queue"],
};

const url = values["db-url"];
const runs = Number(values.runs);

if (url === undefined || !Number.isInteger(runs) || runs < 1) {
  throw new Error("Pass --db-url <url> and a positive --runs.");
}

const root = process.cwd();
const { files } = await schemaPaths(root);
const tools = planToolVersions();

if (tools === undefined) {
  throw new Error("pg-delta or pg-topo is not installed.");
}

const median = (times: readonly number[]): number => {
  const sorted = times.toSorted((a, b) => a - b);

  return sorted[Math.floor(sorted.length / 2)] ?? Number.NaN;
};

async function timed(task: () => Promise<unknown>): Promise<number> {
  const start = performance.now();

  await task();

  return performance.now() - start;
}

const folder = await mkdtemp(join(tmpdir(), "bsb-bench-plan-cache-"));

const diff = (cache: string | undefined) =>
  inStackDiff({
    url,
    root,
    env: {},
    files,
    schemasDir: "supabase/schemas",
    migrations: [],
    assumed,
    ...(cache === undefined
      ? {}
      : { planCache: { store: createPlanStore(cache, "bench"), tools } }),
  });

const results: Record<string, number[]> = {
  "fingerprint only": [],
  "no cache": [],
  "cold (cache on, empty)": [],
  "warm hit": [],
};

try {
  for (let run = 0; run < runs; run += 1) {
    const session = await connect(url);

    try {
      results["fingerprint only"]?.push(
        await timed(() => targetFingerprint(session.client)),
      );
    } finally {
      await session.close();
    }

    results["no cache"]?.push(await timed(() => diff(undefined)));

    const cache = join(folder, String(run));

    results["cold (cache on, empty)"]?.push(await timed(() => diff(cache)));

    let verdict = "";

    results["warm hit"]?.push(
      await timed(async () => {
        verdict = (await diff(cache)).cache;
      }),
    );

    if (verdict !== "hit") {
      throw new Error(`Run ${String(run)} did not hit the cache (${verdict}).`);
    }
  }
} finally {
  await rm(folder, { recursive: true, force: true });
}

process.stdout.write(
  `${String(files.length)} schema files, ${String(runs)} runs, ${tools}\n`,
);

for (const [name, times] of Object.entries(results)) {
  process.stdout.write(
    `${name}: median ${median(times).toFixed(0)} ms (${times.map((time) => time.toFixed(0)).join(", ")})\n`,
  );
}
