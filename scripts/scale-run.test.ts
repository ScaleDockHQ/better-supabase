import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import {
  benchmarkArgs,
  localEndpoints,
  measures,
  PAGE,
  pageBounds,
  sample,
} from "../packages/better-supabase/scripts/scale-run.ts";
import {
  benchCustomer,
  benchName,
  benchTenant,
  customerPlan,
  renderStep,
} from "../packages/better-supabase/scripts/seed-scale-plan.ts";

describe("customer scale fixtures", () => {
  it.each([
    ["100k", 100_000],
    ["1m", 1_000_000],
    ["10m", 10_000_000],
  ] as const)(
    "covers %s exactly without scaling auxiliary tables",
    (tier, volume) => {
      for (const distribution of ["hot", "spread"] as const) {
        const plan = customerPlan(tier, distribution);

        expect(plan.tenants).toBe(distribution === "hot" ? 1 : 1000);
        expect(plan.tenants * plan.perTenant).toBe(volume);

        const [tenants, ...rows] = plan.steps;

        expect(tenants).toMatchObject({ area: "tenants", from: 1, to: 1000 });

        let next = 1;

        for (const step of rows) {
          expect(step).toMatchObject({
            area: "customers",
            from: next,
            vars: { perTenant: plan.perTenant },
          });
          expect(step.to - next + 1).toBeLessThanOrEqual(250_000);

          next = step.to + 1;
        }

        expect(next).toBe(volume + 1);

        const bounds = pageBounds(plan, plan.tenants);

        expect(bounds.base).toBe(volume - plan.perTenant);
        expect(bounds.anchor + PAGE - 1).toBeLessThanOrEqual(volume);
        expect(bounds.offset + PAGE).toBeLessThanOrEqual(plan.perTenant);
      }
    },
  );

  it("renders both SQL templates with stable, distinct ids", () => {
    const templates = customerPlan("smoke", "spread").steps.map((step) => {
      const sql = renderStep(
        readFileSync(`supabase/seeds/scale/${step.file}`, "utf-8"),
        step,
      );

      expect(sql).not.toContain("{{");
      expect(sql).toContain(`generate_series(${step.from}, ${step.to})`);

      return sql;
    });

    expect(templates[1]).toContain("(g - 1) / 250");
    expect(templates[1]).toContain(
      "enable trigger bsb_search_customer_insert;\ncommit;",
    );
    expect(benchCustomer(10_000_000)).toBe(
      "ba5e0000-0000-4000-a000-000000989680",
    );
    expect(benchTenant(1000)).toBe("ba5e0000-0000-4000-9000-0000000003e8");
    expect(benchName(100)).toBe("Scale 00000100");
  });

  it("requires an explicit tier, distribution and mode and has no URL override", () => {
    const args = ["--tier", "100k", "--distribution", "hot", "--mode", "plan"];

    expect(benchmarkArgs(args).plan.rows).toBe(100_000);
    expect(benchmarkArgs(args).indexed).toBe(false);

    const indexed = benchmarkArgs([...args, "--search", "indexed"]);

    expect(indexed.indexed).toBe(true);
    expect(indexed.plan).toEqual(benchmarkArgs(args).plan);

    for (const invalid of [
      args.slice(2),
      args.slice(0, 4),
      [...args, "--db-url", "postgres://example.org"],
      [...args, "--search", "prefix"],
      ["--tier", "huge", "--distribution", "spread", "--mode", "run"],
    ]) {
      expect(() => benchmarkArgs(invalid)).toThrow(/Choose|Unknown option/);
    }
  });
});

describe("local stack guard", () => {
  const root = "/scale";
  const branch = "refs/heads/perf/bench";

  const status = {
    identity: { branch_context: branch, project_root: root },
    runtime: "native",
    lifecycle: "running",
    env: {
      API_URL: "http://127.0.0.1:9000",
      DB_URL: "postgresql://127.0.0.1:9001/postgres",
      PUBLISHABLE_KEY: "sb_publishable_test",
    },
  };

  it("accepts only the running worktree and branch", () => {
    const json = JSON.stringify(status);

    expect(localEndpoints(json, root, branch).api).toBe(status.env.API_URL);
    expect(() => localEndpoints(json, "/other", branch)).toThrow(
      "native stack",
    );
    expect(() => localEndpoints(json, root, "refs/heads/other")).toThrow(
      "native stack",
    );

    for (const changes of [{ runtime: "docker" }, { lifecycle: "stopped" }]) {
      expect(() =>
        localEndpoints(JSON.stringify({ ...status, ...changes }), root, branch),
      ).toThrow("native stack");
    }
  });

  it("rejects non-loopback and redirected connections", () => {
    for (const changes of [
      { API_URL: "https://example.supabase.co" },
      { DB_URL: "postgresql://example.org:5432/postgres" },
      { DB_URL: `${status.env.DB_URL}?host=example.org` },
      { API_URL: "http://127.0.0.1:9000@other.test:9000" },
    ]) {
      expect(() =>
        localEndpoints(
          JSON.stringify({ ...status, env: { ...status.env, ...changes } }),
          root,
          branch,
        ),
      ).toThrow("local native stack");
    }
  });
});

describe("scale samples", () => {
  it("uses nearest ranks, successful throughput and no latency for all failures", () => {
    const samples = Array.from({ length: 100 }, (_, i) => 100 - i);

    expect(measures(samples, 2000)).toMatchObject({
      successesPerSecond: 50,
      p50Ms: 50,
      p95Ms: 95,
      p99Ms: 99,
    });
    expect(measures([], 50)).toMatchObject({
      successes: 0,
      p50Ms: null,
      p95Ms: null,
      p99Ms: null,
    });
  });

  it("bounds the total attempts and counts failures separately", async () => {
    const active = new Set<number>();

    const result = await sample(4, 17, (n, worker) => {
      active.add(worker);

      return n % 4 === 0
        ? Promise.reject(new TypeError("not logged"))
        : Promise.resolve();
    });

    expect(active.size).toBe(4);
    expect(result).toMatchObject({
      attempts: 17,
      successes: 12,
      failed: 5,
      errors: { TypeError: 5 },
    });
  });
});
