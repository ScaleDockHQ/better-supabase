/**
 * Run `node tests/better-result/lookup.bench.ts` from the package. A request
 * builds a result view and reads the same repository multiple times. The
 * executor answers locally so network time cannot mask the lookup.
 */
import { Result } from "better-result";

import type { Executor } from "../../src/core/executor.ts";
import type { TableMeta } from "../../src/schema/types.ts";

import { withBetterResult } from "../../src/better-result/index.ts";
import { provideConnectionRuntime } from "../../src/core/define-runtime-full.ts";
import { createSupabase } from "../../src/core/define.ts";
import { ok } from "../../src/core/result.ts";
import { schema } from "../fixtures/generated-camel.ts";

provideConnectionRuntime();

const executor: Executor = {
  name: "local",
  execute: () => Promise.resolve(ok({ rows: [{ id: "c1" }], count: 1 })),
};

function fixture(size: number) {
  const customers = schema.meta.tables["customers"];

  if (!customers) {
    throw new Error("Missing fixture table");
  }

  const tableGetters: Record<string, () => Promise<TableMeta>> = {
    customers: () => Promise.resolve(customers),
  };

  for (let i = 1; i < size; i += 1) {
    tableGetters[`other${String(i)}`] = () => {
      throw new Error("Unrelated table loaded");
    };
  }

  const app = createSupabase({
    ...schema,
    meta: {
      ...schema.meta,
      tables: { customers },
      tableGetters,
      lazyTables: true,
    },
  });

  const connect = () =>
    withBetterResult(app.connect(executor), { Result, mapError: String });

  const view = connect();

  return {
    request: () => connect().customers,
    lookup: () => view.customers,
    read: () => view.customers.list({ select: ["id"] }),
  };
}

function median(samples: readonly number[]): number {
  const sorted = samples.toSorted((a, b) => a - b);

  return Number(sorted[Math.floor(sorted.length / 2)]?.toFixed(3));
}

function measure(run: () => unknown): number {
  const times = [];

  for (let sample = 0; sample < 13; sample += 1) {
    const start = performance.now();

    for (let i = 0; i < 1000; i += 1) {
      if (!run()) {
        throw new Error("Missing repository");
      }
    }

    if (sample >= 2) {
      times.push(performance.now() - start);
    }
  }

  return median(times);
}

for (const tables of [5, 289, 1200]) {
  const { lookup, request, read } = fixture(tables);
  const reads = [];

  for (let sample = 0; sample < 13; sample += 1) {
    const start = performance.now();

    for (let i = 0; i < 1000; i += 1) {
      const result = await read();

      if (!result.isOk() || result.value[0]?.id !== "c1") {
        throw new Error("Unexpected row");
      }
    }

    if (sample >= 2) {
      reads.push(performance.now() - start);
    }
  }

  console.log({
    tables,
    requestToFirstRepositoryUs: measure(request),
    lookupUs: measure(lookup),
    listUs: median(reads),
  });
}
