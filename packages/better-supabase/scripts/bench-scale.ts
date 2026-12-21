import { execFileSync } from "node:child_process";
import { appendFileSync, mkdirSync } from "node:fs";
import { cpus, platform, totalmem } from "node:os";

import type { CustomerPlan } from "./seed-scale-plan.ts";

import {
  explain,
  openDatabase,
  prepare,
  resources,
  stack,
} from "./scale-db.ts";
import { benchmarkArgs, paths, sample, workloads } from "./scale-run.ts";
import { callers, routeServer } from "./scale-workloads.ts";

const { mode, plan, indexed } = benchmarkArgs(process.argv.slice(2));

async function measure(
  dataset: CustomerPlan,
  api: string,
  key: string,
  record: (kind: string, data: object) => void,
) {
  const members = await callers(dataset, api, key);
  const server = await routeServer(indexed);
  const smoke = dataset.tier === "smoke";
  let startTenant = 0;
  let failures = 0;
  const deadline = Date.now() + 3_600_000;

  try {
    for (const workload of workloads) {
      for (const clients of smoke ? [1, 4] : [1, 4, 16, 32]) {
        for (let trial = 1; trial <= (smoke ? 1 : 3); trial += 1) {
          const first = startTenant;

          const group = Array.from(
            { length: clients },
            (_, i) => members[(first + i) % members.length]!,
          );

          startTenant += clients;

          // Rotate the first path so a cold database page does not always
          // favour the same comparison in the next two paths.
          for (let i = 0; i < paths.length; i += 1) {
            if (Date.now() > deadline) {
              throw new Error(
                "Measurement exceeded one hour. See the partial report.",
              );
            }

            const path = paths[(i + trial - 1) % paths.length]!;

            const workers = group.map((member) =>
              server.worker(member, path, workload),
            );

            for (const phase of ["cold", "warm"]) {
              const limit = phase === "cold" ? clients : smoke ? 8 : 128;

              const metrics = await sample(clients, limit, (n, worker) =>
                workers[worker]!(phase === "cold" ? n : n + clients),
              );

              failures += metrics.failed;
              record("sample", {
                path,
                workload:
                  indexed && workload === "search" ? "searchIndexed" : workload,
                clients,
                trial,
                phase,
                firstTenant: group[0]?.tenant,
                ...metrics,
              });
            }

            server.clear();
          }
        }
      }

      console.error(`${workload}: ${failures} cumulative failures`);
    }
  } finally {
    server.close();
  }

  return failures;
}

async function run() {
  const file = `tmp/scale/${plan.tier}-${plan.distribution}-${Date.now()}.jsonl`;

  function record(kind: string, data: object) {
    appendFileSync(file, `${JSON.stringify({ kind, ...data })}\n`);
  }

  const { api, db, key } = stack();
  const connection = await openDatabase(db);

  try {
    mkdirSync("tmp/scale", { recursive: true });
    console.log(file);
    record("run", {
      format: 1,
      mode,
      search: indexed ? "indexed" : "contains",
      plan,
      started: new Date().toISOString(),
      node: process.version,
      commit: execFileSync("git", ["rev-parse", "HEAD"], {
        encoding: "utf-8",
      }).trim(),
      platform: platform(),
      cpu: cpus()[0]?.model,
      logicalCpus: cpus().length,
      memoryBytes: totalmem(),
    });
    const started = performance.now();
    const fixture = await prepare(connection, plan, mode === "reuse", indexed);
    record("fixture", {
      ...fixture,
      prepareMs: performance.now() - started,
      resources: await resources(connection),
    });

    const failures =
      mode === "prepare" ? 0 : await measure(plan, api, key, record);

    record("after", { resources: await resources(connection) });
    record("plans", await explain(connection, plan, indexed));
    record("complete", { failures, finished: new Date().toISOString() });

    if (failures) {
      process.exitCode = 1;
    }
  } finally {
    await connection.end();
  }
}

if (mode === "plan") {
  console.log(JSON.stringify(indexed ? { ...plan, search: "indexed" } : plan));
} else {
  await run();
}
