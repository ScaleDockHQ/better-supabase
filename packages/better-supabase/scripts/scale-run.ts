import { parseArgs } from "node:util";
import * as v from "valibot";

import type { CustomerPlan } from "./seed-scale-plan.ts";

import { CUSTOMER_VOLUMES, customerPlan } from "./seed-scale-plan.ts";

export function benchmarkArgs(args: string[]): {
  mode: "run" | "prepare" | "reuse" | "plan";
  indexed: boolean;
  plan: CustomerPlan;
} {
  const { values } = parseArgs({
    args,
    options: {
      tier: { type: "string" },
      distribution: { type: "string" },
      mode: { type: "string" },
      search: { type: "string", default: "contains" },
    },
  });

  const { tier, distribution, mode, search } = values;

  if (tier !== "smoke" && tier !== "100k" && tier !== "1m" && tier !== "10m") {
    throw new Error(
      `Choose --tier ${Object.keys(CUSTOMER_VOLUMES).join("|")}.`,
    );
  }

  if (distribution !== "hot" && distribution !== "spread") {
    throw new Error("Choose --distribution hot|spread.");
  }

  if (
    mode !== "run" &&
    mode !== "prepare" &&
    mode !== "reuse" &&
    mode !== "plan"
  ) {
    throw new Error("Choose --mode plan|prepare|run|reuse.");
  }

  if (search !== "contains" && search !== "indexed") {
    throw new Error("Choose --search contains|indexed.");
  }

  return {
    mode,
    indexed: search === "indexed",
    plan: customerPlan(tier, distribution),
  };
}

const stackStatus = v.object({
  identity: v.object({ branch_context: v.string(), project_root: v.string() }),
  runtime: v.string(),
  lifecycle: v.string(),
  env: v.object({
    DB_URL: v.string(),
    API_URL: v.string(),
    PUBLISHABLE_KEY: v.string(),
  }),
});

export function localEndpoints(
  json: string,
  root: string,
  branch: string,
): { db: string; api: string; key: string } {
  // CLI status also includes private keys. Never put it in a validation error.
  const parsed = v.safeParse(stackStatus, JSON.parse(json));

  if (!parsed.success) {
    throw new Error("Expected a native stack status with local endpoints.");
  }

  const status = parsed.output;

  if (
    status.identity.project_root !== root ||
    status.identity.branch_context !== branch ||
    !branch.startsWith("refs/heads/") ||
    ["refs/heads/main", "refs/heads/develop"].includes(branch) ||
    status.runtime !== "native" ||
    status.lifecycle !== "running"
  ) {
    throw new Error("Start this topic worktree's native stack first.");
  }

  const { DB_URL, API_URL, PUBLISHABLE_KEY } = status.env;
  const db = new URL(DB_URL);
  const api = new URL(API_URL);

  if (
    ![api, db].every(
      (url) =>
        url.hostname === "127.0.0.1" && url.port && !url.search && !url.hash,
    ) ||
    !["postgres:", "postgresql:"].includes(db.protocol) ||
    db.pathname !== "/postgres" ||
    api.protocol !== "http:" ||
    api.pathname !== "/" ||
    api.username ||
    api.password ||
    !PUBLISHABLE_KEY.startsWith("sb_publishable_")
  ) {
    throw new Error(
      "Expected local native stack endpoints and publishable key.",
    );
  }

  return { db: db.href, api: api.origin, key: PUBLISHABLE_KEY };
}

export const workloads = [
  "page",
  "deep",
  "offset",
  "search",
  "count",
  "mixed",
  "miss",
  "batch",
] as const;

export type Workload = (typeof workloads)[number];

export const paths = ["postgrest", "repository", "http"] as const;

export type Path = (typeof paths)[number];

export const PAGE = 25;
export const BATCH = 10;

export function pageBounds(
  plan: CustomerPlan,
  tenant: number,
): { base: number; anchor: number; offset: number } {
  const base = (tenant - 1) * plan.perTenant;

  const depth = Math.min(
    plan.perTenant - PAGE,
    Math.floor(plan.perTenant * 0.9),
  );

  return { base, anchor: base + depth + 1, offset: Math.min(depth, 10_000) };
}

interface Measures {
  successes: number;
  successesPerSecond: number;
  elapsedMs: number;
  p50Ms: number | null;
  p95Ms: number | null;
  p99Ms: number | null;
}

export function measures(samples: number[], elapsedMs: number): Measures {
  const times = samples.toSorted((a, b) => a - b);

  const percentile = (p: number) =>
    times[Math.ceil(p * times.length) - 1] ?? null;

  return {
    successes: times.length,
    successesPerSecond: (times.length * 1000) / elapsedMs,
    elapsedMs,
    p50Ms: percentile(0.5),
    p95Ms: percentile(0.95),
    p99Ms: percentile(0.99),
  };
}

interface Sample extends Measures {
  attempts: number;
  errors: Record<string, number>;
  failed: number;
  cpuUserMs: number;
  cpuSystemMs: number;
  rssPeakBytes: number;
}

export async function sample(
  clients: number,
  limit: number,
  run: (n: number, worker: number) => Promise<void>,
): Promise<Sample> {
  const latency: number[] = [];
  const errors: Record<string, number> = {};
  let attempts = 0;
  let rssPeakBytes = process.memoryUsage.rss();
  const cpu = process.cpuUsage();
  const start = performance.now();

  async function worker(index: number) {
    while (attempts < limit && performance.now() - start < 5000) {
      const n = attempts;
      attempts += 1;
      const before = performance.now();

      try {
        await run(n, index);
        latency.push(performance.now() - before);
      } catch (error) {
        const code =
          error instanceof Error && "code" in error
            ? `${error.name}:${String(error.code)}`
            : error instanceof Error
              ? error.name
              : "unknown";

        errors[code] = (errors[code] ?? 0) + 1;
      }

      rssPeakBytes = Math.max(rssPeakBytes, process.memoryUsage.rss());
    }
  }

  await Promise.all(Array.from({ length: clients }, (_, i) => worker(i)));
  const elapsed = performance.now() - start;
  const usage = process.cpuUsage(cpu);

  return {
    attempts,
    errors,
    failed: attempts - latency.length,
    ...measures(latency, elapsed),
    cpuUserMs: usage.user / 1000,
    cpuSystemMs: usage.system / 1000,
    rssPeakBytes,
  };
}
