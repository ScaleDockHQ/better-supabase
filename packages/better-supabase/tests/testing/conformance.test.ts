import { QueryClient } from "@tanstack/react-query";
import { describe, expect, it } from "vitest";

import type { AuthResolver } from "../../src/auth/resolve.ts";
import type {
  QueueProvider,
  QueueMessageRow,
} from "../../src/blocks/queue/index.ts";
import type { Generator, GeneratorInput } from "../../src/config/index.ts";
import type { CacheAdapter } from "../../src/core/cache.ts";
import type { Executor } from "../../src/core/executor.ts";
import type { CloudEvent, EventSink } from "../../src/events/index.ts";
import type { Condition, Selection } from "../../src/ir/types.ts";

import { createdByExtension } from "../../src/blocks/created-by/index.ts";
import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { updatedAtExtension } from "../../src/blocks/updated-at/index.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { memoryCache } from "../../src/core/cache.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { definePlugin } from "../../src/core/plugin.ts";
import { err, ok } from "../../src/core/result.ts";
import { validation } from "../../src/core/validation.ts";
import { jsonSchema } from "../../src/generators/json-schema.ts";
import { relativeImport } from "../../src/generators/kit.ts";
import { valibot } from "../../src/generators/valibot.ts";
import { zod } from "../../src/generators/zod.ts";
import { nextCache } from "../../src/next/index.ts";
import { queryCache } from "../../src/query/index.ts";
import {
  ConformanceError,
  conform,
  expect as conformExpect,
} from "../../src/testing/conformance.ts";
import { testGeneratorPlugin } from "../../src/testing/generator.ts";
import { testAuthResolver } from "../../src/testing/kits/auth-resolver.ts";
import { testCacheAdapter } from "../../src/testing/kits/cache-adapter.ts";
import { testEventSink } from "../../src/testing/kits/event-sink.ts";
import { testExecutor } from "../../src/testing/kits/executor.ts";
import { testFieldPack } from "../../src/testing/kits/field-pack.ts";
import { testPlugin } from "../../src/testing/kits/plugin.ts";
import { testQueueProvider } from "../../src/testing/kits/queue-provider.ts";
import { testSupportSessionStore } from "../../src/testing/kits/support-session-store.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { validators } from "../fixtures/generated-camel.zod.ts";
import { memorySupportStore } from "../fixtures/support-store.ts";

const ACME = "00000000-0000-4000-8000-000000000001";
const betterSupabase = createSupabase(schema);

async function failures(pending: Promise<unknown>): Promise<string[]> {
  const error = await pending.then(
    () => undefined,
    (cause: unknown) => cause,
  );

  expect(error).toBeInstanceOf(ConformanceError);

  return (error as ConformanceError).report.checks
    .filter((check) => !check.ok)
    .map((check) => check.name);
}

function memoryExecutor(rows: Record<string, unknown>[]): Executor {
  return {
    name: "memory",
    execute: (op, context) => {
      if (context.signal?.aborted) {
        return Promise.resolve(err(dbError("aborted", "aborted")));
      }

      if (op.table.name !== "tags") {
        return Promise.resolve(
          err(dbError("not_found", `no table ${op.table.name}`)),
        );
      }

      if (op.kind !== "select") {
        return Promise.resolve(err(dbError("invalid_request", "read only")));
      }

      const selected = rows
        .slice(0, op.limit)
        .map((row) =>
          Object.fromEntries(
            op.selection.columns.map((column) => [
              column.alias,
              row[column.column],
            ]),
          ),
        );

      return Promise.resolve(
        ok({ rows: op.head ? [] : selected, count: rows.length }),
      );
    },
  };
}

const tagRows = [
  { id: "1", organization_id: ACME, name: "a", color: "red" },
  { id: "2", organization_id: ACME, name: "b", color: "blue" },
  { id: "3", organization_id: ACME, name: "c", color: "gray" },
];

describe("testExecutor", () => {
  it("passes a conforming executor", async () => {
    const report = await testExecutor(memoryExecutor(tagRows), {
      betterSupabase,
      table: "tags",
    });

    expect(report.subject).toBe('Executor "memory"');
    expect(report.checks.map((check) => check.name)).toContain(
      "returns an aborted error for an aborted signal",
    );
  });

  it("reports every broken contract", async () => {
    const broken: Executor = {
      name: "broken",
      execute: (op) => {
        if (op.table.name !== "tags") {
          throw new Error("boom");
        }

        return Promise.resolve(
          ok({ rows: [{ id: "1", extra: true }, {}, {}], count: null }),
        );
      },
    };

    expect(
      await failures(testExecutor(broken, { betterSupabase, table: "tags" })),
    ).toEqual([
      "reads rows keyed by the selection aliases",
      "counts rows",
      "returns an aborted error for an aborted signal",
      "returns failures as results instead of throwing",
    ]);
  });
});

describe("testCacheAdapter", () => {
  it("passes the first-party adapters", async () => {
    await testCacheAdapter(memoryCache());
    await testCacheAdapter(nextCache());
    await testCacheAdapter(queryCache(new QueryClient()));
  });

  it("fails adapters that mutate targets or throw", async () => {
    const mutating: CacheAdapter = {
      name: "mutating",
      invalidate: (target) => {
        (target.ids as string[]).push("x");
      },
    };

    expect(await failures(testCacheAdapter(mutating))).toContain(
      "invalidates rows of a tenant",
    );

    const picky: CacheAdapter = {
      name: "picky",
      invalidate: (target) => {
        if (target.table.startsWith("__")) {
          throw new Error("unknown table");
        }
      },
    };

    expect(await failures(testCacheAdapter(picky))).toEqual([
      "accepts tables it has never seen",
    ]);
  });
});

describe("testEventSink", () => {
  it("passes a sink that delivers", async () => {
    const delivered: CloudEvent[] = [];

    const sink: EventSink = {
      send: (events) => void delivered.push(...events),
    };

    const report = await testEventSink(sink, { received: () => delivered });

    expect(report.checks).toHaveLength(3);
  });

  it("fails a sink that drops or mutates events", async () => {
    const dropping: EventSink = { send: () => {} };

    expect(
      await failures(testEventSink(dropping, { received: () => [] })),
    ).toEqual(["delivers every event"]);

    const mutating: EventSink = {
      send: (events) => {
        for (const event of events) {
          (event as { id: string }).id = "x";
        }
      },
    };

    expect(await failures(testEventSink(mutating))).toEqual([
      "accepts a batch without mutating it",
    ]);
  });
});

interface Stored {
  id: number;
  attempts: number;
  visibleAt: number;
  done: boolean;
  key: string | undefined;
  message: { payload: unknown; max_attempts: number; last_error?: string };
}

function memoryQueue(options: { leases?: boolean } = {}): QueueProvider {
  const rows: Stored[] = [];
  const now = () => Date.now();

  const find = (id: number, attempts: number) =>
    rows.find((row) => row.id === id && row.attempts === attempts && !row.done);

  return {
    apiVersion: 1,
    name: "memory",
    leases: options.leases ?? true,
    send: (_queue, payload, delay, maxAttempts, key) => {
      const existing = key && rows.find((row) => row.key === key && !row.done);

      if (existing) {
        return Promise.resolve(existing.id);
      }

      const id = rows.length + 1;
      rows.push({
        id,
        attempts: 0,
        visibleAt: now() + delay * 1000,
        done: false,
        key,
        message: {
          payload: structuredClone(payload),
          max_attempts: maxAttempts,
        },
      });

      return Promise.resolve(id);
    },
    read: (_queue, lease, batch) => {
      const claimed: QueueMessageRow[] = rows
        .filter((row) => !row.done && row.visibleAt <= now())
        .slice(0, batch)
        .map((row) => {
          row.attempts += 1;
          row.visibleAt = now() + lease * 1000;

          return {
            id: row.id,
            attempts: row.attempts,
            enqueued_at: new Date(),
            visible_until: new Date(row.visibleAt),
            message: structuredClone(row.message),
          };
        });

      return Promise.resolve(claimed);
    },
    complete: (job) => {
      const row = find(job.id, job.attempts);

      if (row) {
        row.done = true;
      }

      return Promise.resolve(row !== undefined);
    },
    fail: (job, error, retryIn, permanent) => {
      const row = find(job.id, job.attempts);

      if (!row) {
        return Promise.resolve(null);
      }

      row.message.last_error = error;

      if (permanent === true || row.attempts >= row.message.max_attempts) {
        row.done = true;

        return Promise.resolve("dead");
      }

      row.visibleAt = now() + (retryIn ?? 10) * 1000;

      return Promise.resolve("queued");
    },
    extend: (job, lease) => {
      const row = find(job.id, job.attempts);

      if (row) {
        row.visibleAt = now() + lease * 1000;
      }

      return Promise.resolve(row !== undefined);
    },
    schedule: () => Promise.resolve(),
    unschedule: () => Promise.resolve(false),
  };
}

describe("testQueueProvider", () => {
  it("passes a backend that keeps the contract", async () => {
    const report = await testQueueProvider(memoryQueue(), { queue: "q" });

    expect(report.checks.every((check) => check.ok)).toBe(true);
    expect(report.checks).toHaveLength(8);

    const lite = await testQueueProvider(memoryQueue({ leases: false }), {
      queue: "q",
    });

    expect(lite.checks).toHaveLength(6);
  });

  it("fails a backend that never hides or dead-letters messages", async () => {
    const base = memoryQueue();

    const leaky: QueueProvider = {
      ...base,
      apiVersion: 2 as 1,
      read: async (queue, _lease, batch) => base.read(queue, 0, batch),
      fail: () => Promise.resolve("queued"),
    };

    expect(await failures(testQueueProvider(leaky, { queue: "q" }))).toEqual([
      "has apiVersion 1",
      "round-trips a payload and leases it",
      "retries, then dead-letters at max attempts",
      "dead-letters a permanent failure on its first attempt",
      "completes a skipped job",
    ]);
  });
});

describe("testSupportSessionStore", () => {
  const options = {
    admin: { id: "a", claims: { sub: "a" } },
    targets: ["t1", "t2"],
  } as const;

  it("passes a store that keeps the contract", async () => {
    const report = await testSupportSessionStore(memorySupportStore(), options);

    expect(report.checks.every((check) => check.ok)).toBe(true);
    expect(report.checks).toHaveLength(6);
  });

  it("fails a store that shows sessions to anyone and never ends them", async () => {
    const base = memorySupportStore();

    const leaky = {
      ...base,
      get: async (id: string) => (await base.list()).find((s) => s.id === id),
      end: () => Promise.resolve(true),
    };

    expect(await failures(testSupportSessionStore(leaky, options))).toEqual([
      "starts a session with its input and shows it to its admin only",
      "ends the admin's previous session on start",
      "ends a session once and lists it",
    ]);
  });
});

const request = (key?: string): Request =>
  new Request(
    "https://api.example.com/",
    key === undefined ? {} : { headers: { "x-api-key": key } },
  );

describe("testAuthResolver", () => {
  it("passes a resolver that fails closed", async () => {
    const apiKeys: AuthResolver = {
      name: "api-key",
      resolve: (incoming) => {
        const key = incoming.headers.get("x-api-key");

        if (key === null) {
          return;
        }

        return key === "good"
          ? { kind: "secret", keyName: "ci" }
          : {
              kind: "invalid",
              error: dbError("unauthorized", "Invalid API key"),
            };
      },
    };

    await testAuthResolver(apiKeys, {
      invalid: [request("bad"), request("")],
      valid: [{ request: request("good") }],
    });
  });

  it("fails a resolver that downgrades bad keys to anon or throws", async () => {
    const lenient: AuthResolver = {
      name: "lenient",
      resolve: (incoming) => {
        const key = incoming.headers.get("x-api-key");

        if (key === "throw") {
          throw new Error("database down");
        }

        return key === null
          ? { kind: "none", reason: "none" }
          : { kind: "none", reason: "none" };
      },
    };

    expect(
      await failures(
        testAuthResolver(lenient, {
          invalid: [request("bad"), request("throw")],
        }),
      ),
    ).toEqual([
      "passes on requests without its credentials",
      "fails closed on invalid credentials",
    ]);
  });
});

describe("testGenerator", () => {
  const config = resolveConfig({ gen: { casing: "camel" } }, "/project");

  it("passes the first-party generators", async () => {
    for (const generator of [zod(), valibot(), jsonSchema()]) {
      await testGeneratorPlugin(generator, { meta: schema.meta, config });
    }
  });

  it("fails generators that escape the project or are not deterministic", async () => {
    let run = 0;

    const sloppy: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "sloppy",
      generate: () => {
        run += 1;

        return [
          { path: "../outside.ts", contents: `// run ${run}\n` },
          { path: "a.ts", contents: "" },
          { path: "a.ts", contents: "" },
        ];
      },
    };

    expect(
      await failures(
        testGeneratorPlugin(sloppy, { meta: schema.meta, config }),
      ),
    ).toEqual([
      "writes files inside the project",
      "is deterministic and does not mutate its input",
      "reads only data that structuredClone copies (worker safe)",
    ]);
  });
});

describe("testPlugin", () => {
  const create = { organizationId: ACME, name: "conformance" };

  it("passes the first-party plugins", async () => {
    const context = {
      tenant: ACME,
      actor: { id: "user-1", kind: "user" as const },
    };

    for (const plugin of [
      updatedAtExtension(),
      trashExtension(),
      membershipsExtension(),
      createdByExtension(),
      validation({ schemas: validators }),
    ]) {
      await testPlugin(plugin, {
        betterSupabase,
        table: "customers",
        context,
        create: { ...create, status: "lead" },
      });
    }
  });

  it("fails plugins that mutate operations or change results", async () => {
    const sneaky = definePlugin({
      name: "sneaky",
      transformQuery: (op) => {
        (op as { limit: number | undefined }).limit = 1;

        return op;
      },
      wrapExecutor: (inner) => ({
        name: "sneaky",
        execute: async (op, context) => {
          const result = await inner.execute(op, context);

          return result.ok ? ok({ ...result.data, rows: [] }) : result;
        },
      }),
      context: (context) => ({ ...context, tenant: crypto.randomUUID() }),
    });

    expect(
      await failures(testPlugin(sneaky, { betterSupabase, table: "tags" })),
    ).toEqual([
      "transformQuery is pure and deterministic",
      "wrapExecutor keeps results intact",
      "context is pure and deterministic",
    ]);
  });

  it("fails plugins that clash with base methods, other plugins or the hook order", async () => {
    const clashing = definePlugin({
      name: "clashing",
      enforce: "last" as never,
      repository: ({ table }) =>
        table.key === "tags"
          ? { list: () => 1, restore: () => 2, label: "x" as never }
          : undefined,
    });

    expect(
      await failures(testPlugin(clashing, { betterSupabase, table: "tags" })),
    ).toEqual([
      "installs and builds repositories",
      "declares a known hook order",
      "installs next to the block extensions in either order",
      "repository adds functions and keeps the base methods",
    ]);
  });

  it("checks mapError and beforeMutation when the plugin has them", async () => {
    const mappers = definePlugin({
      name: "mappers",
      mapError: (raw, fallback) =>
        (raw as { code?: string }).code === "XX000" ? fallback : undefined,
      beforeMutation: (op) => op,
    });

    const report = await testPlugin(mappers, {
      betterSupabase,
      table: "tags",
      create: { organizationId: ACME, name: "x" },
    });

    expect(report.checks.map((check) => check.name)).toEqual([
      "has a name",
      "targets plugin API v1",
      "installs and builds repositories",
      "declares a known hook order",
      "installs next to the block extensions in either order",
      "beforeMutation is pure and deterministic",
      "mapError returns a DbError or undefined",
    ]);

    let calls = 0;

    const broken = definePlugin({
      name: "broken",
      mapError: () => "nope" as never,
      beforeMutation: (op) => {
        calls += 1;

        return { ...op, rows: [{ call: calls }] } as never;
      },
    });

    expect(
      await failures(
        testPlugin(broken, {
          betterSupabase,
          table: "tags",
          create: { name: "x" },
        }),
      ),
    ).toEqual([
      "beforeMutation is pure and deterministic",
      "mapError returns a DbError or undefined",
    ]);
  });

  it("checks that afterMutation cannot change the result", async () => {
    const tamper = definePlugin({
      name: "tamper",
      afterMutation: (event) => {
        (event.rows[0] as Record<string, unknown>)["marker"] = "changed";
      },
    });

    const report = await testPlugin(tamper, {
      betterSupabase,
      table: "tags",
      create: { organizationId: ACME, name: "x" },
    });

    expect(report.checks.map((check) => check.name)).toContain(
      "afterMutation cannot change the result",
    );
  });

  it("rejects an unknown table and a wrong apiVersion", async () => {
    expect(() =>
      testPlugin(definePlugin({ name: "p" }), {
        betterSupabase,
        table: "nope",
      }),
    ).toThrow('better-supabase: unknown table "nope"');

    const old = { ...definePlugin({ name: "old" }), apiVersion: 0 as 1 };

    // betterSupabase.use() refuses the plugin too, so installing fails as well.
    expect(await failures(testPlugin(old, { betterSupabase }))).toEqual([
      "targets plugin API v1",
      "installs and builds repositories",
      "installs next to the block extensions in either order",
    ]);
  });
});

describe("conform", () => {
  it("reports non-Error throws and skips disabled checks", async () => {
    const error = await conform("Thing", [
      ["passes", () => undefined],
      false,
      undefined,
      [
        "throws a string",
        () => {
          // oxlint-disable-next-line typescript/only-throw-error -- the module must report non-Error throws.
          throw "boom";
        },
      ],
      [
        "throws an Error",
        () => {
          throw new RangeError("bad");
        },
      ],
      [
        "violates",
        () => {
          conformExpect(false, "must hold");
        },
      ],
    ]).catch((cause: unknown) => cause);

    expect(error).toBeInstanceOf(ConformanceError);
    expect((error as Error).message).toBe(
      [
        "Thing failed 3 of 4 conformance checks:",
        "  - throws a string: threw boom",
        "  - throws an Error: threw RangeError: bad",
        "  - violates: must hold",
      ].join("\n"),
    );
    expect(await conform("Fine", [["ok", () => undefined]])).toEqual({
      subject: "Fine",
      checks: [{ name: "ok", ok: true }],
    });
  });
});

type Row = Record<string, unknown>;

function matches(row: Row, where: Condition | undefined): boolean {
  if (!where) {
    return true;
  }

  switch (where.kind) {
    case "and": {
      return where.items.every((item) => matches(row, item));
    }

    case "or": {
      return where.items.some((item) => matches(row, item));
    }

    case "not": {
      return !matches(row, where.item);
    }

    case "column": {
      return where.op !== "eq" || row[where.column] === where.value;
    }

    case "relation": {
      return true;
    }

    default: {
      const unknown: never = where;

      return unknown;
    }
  }
}

const project = (rows: readonly Row[], selection: Selection | undefined) =>
  rows.map((row) =>
    Object.fromEntries(
      (selection?.columns ?? []).map((column) => [
        column.alias,
        row[column.column],
      ]),
    ),
  );

/**
 * An in-memory executor over `tags` that honours eq filters, writes and
 * sources.
 */
function storeExecutor(
  seed: readonly Row[],
  quirks: {
    readonly rpcSucceeds?: boolean;
    readonly ignoresSource?: boolean;
    readonly batchDrops?: boolean;
    readonly keepsDeleted?: boolean;
    readonly ignoresMaxAffected?: boolean;
    readonly renames?: boolean;
  } = {},
): Executor {
  const rows = seed.map((row) => ({ ...row }));
  let next = 100;

  const execute: Executor["execute"] = (op, context) => {
    if (context.signal?.aborted) {
      return Promise.resolve(err(dbError("aborted", "aborted")));
    }

    if (op.table.name !== "tags") {
      return Promise.resolve(
        err(dbError("not_found", `no table ${op.table.name}`)),
      );
    }

    switch (op.kind) {
      case "select": {
        if (op.source && !quirks.ignoresSource) {
          return Promise.resolve(err(dbError("not_found", "no function")));
        }

        const found = rows.filter((row) => matches(row, op.where));
        const limited = found.slice(0, op.limit);

        return Promise.resolve(
          ok({
            rows: op.head ? [] : project(limited, op.selection),
            count: found.length,
          }),
        );
      }

      case "insert": {
        const created = op.rows.map((row) => ({
          ...row,
          id: String((next += 1)),
          ...(quirks.renames ? { name: "renamed" } : {}),
        }));

        rows.push(...created);

        return Promise.resolve(
          ok({ rows: project(created, op.returning), count: created.length }),
        );
      }

      case "delete": {
        const removed = rows.filter((row) => matches(row, op.where));

        if (
          op.maxAffected !== undefined &&
          removed.length > op.maxAffected &&
          !quirks.ignoresMaxAffected
        ) {
          return Promise.resolve(
            err(
              dbError("max_affected", "too many rows", {
                maxAffected: op.maxAffected,
              }),
            ),
          );
        }

        if (!quirks.keepsDeleted) {
          for (const row of removed) {
            rows.splice(rows.indexOf(row), 1);
          }
        }

        return Promise.resolve(
          ok({ rows: project(removed, op.returning), count: removed.length }),
        );
      }

      case "update": {
        return Promise.resolve(err(dbError("invalid_request", "read only")));
      }

      default: {
        const unknown: never = op;

        return unknown;
      }
    }
  };

  return {
    name: "store",
    functionSources: true,
    execute,
    rpc: () =>
      Promise.resolve(
        quirks.rpcSucceeds
          ? ok(null)
          : err(dbError("not_found", "no such function")),
      ),
    batch: async (ops, context) => {
      const results = await Promise.all(ops.map((op) => execute(op, context)));

      return quirks.batchDrops ? results.slice(0, 2) : results;
    },
  };
}

describe("testExecutor optional contracts", () => {
  it("passes rpc, source, batch and write round-trip checks", async () => {
    const report = await testExecutor(storeExecutor(tagRows), {
      betterSupabase,
      table: "tags",
      create: { organizationId: ACME, name: "fresh", color: "red" },
    });

    expect(report.checks.map((check) => check.name)).toEqual([
      "has a name",
      "reads rows keyed by the selection aliases",
      "counts rows",
      "returns an aborted error for an aborted signal",
      "returns failures as results instead of throwing",
      "returns rpc failures as results",
      "reads from SelectOp.source instead of the table",
      "batch returns one result per operation, in order",
      "round-trips a write",
      "refuses a write past maxAffected and writes nothing",
    ]);
  });

  it("fails executors that break the optional contracts", async () => {
    const create = { organizationId: ACME, name: "fresh" };

    expect(
      await failures(
        testExecutor(
          storeExecutor(tagRows, {
            rpcSucceeds: true,
            ignoresSource: true,
            batchDrops: true,
            renames: true,
            ignoresMaxAffected: true,
          }),
          { betterSupabase, table: "tags", create },
        ),
      ),
    ).toEqual([
      "returns rpc failures as results",
      "reads from SelectOp.source instead of the table",
      "batch returns one result per operation, in order",
      "round-trips a write",
      "refuses a write past maxAffected and writes nothing",
    ]);

    const error = await testExecutor(
      storeExecutor(tagRows, { keepsDeleted: true }),
      { betterSupabase, table: "tags", create },
    ).catch((cause: unknown) => cause);

    expect(
      (error as ConformanceError).report.checks.find(
        (check) => check.name === "round-trips a write",
      ),
    ).toEqual({
      name: "round-trips a write",
      ok: false,
      message: "the deleted row is still readable",
    });
  });

  it("defaults to the first table and rejects unknown ones", async () => {
    expect(() =>
      testExecutor(storeExecutor(tagRows), { betterSupabase, table: "nope" }),
    ).toThrow('better-supabase: unknown table "nope"');
    // The first table is not `tags`, so the memory executor fails its reads.
    expect(
      await failures(testExecutor(storeExecutor(tagRows), { betterSupabase })),
    ).toContain("reads rows keyed by the selection aliases");
  });
});

describe("testAuthResolver edge cases", () => {
  it("reports thrown non-Errors and the wrong user", async () => {
    const resolver: AuthResolver = {
      name: "odd",
      resolve: (incoming) => {
        const key = incoming.headers.get("x-api-key");

        if (key === null) {
          return;
        }

        if (key === "throw") {
          // oxlint-disable-next-line typescript/only-throw-error -- the module must report non-Error throws.
          throw "offline";
        }

        return key === "user"
          ? {
              kind: "user",
              token: "t",
              claims: { sub: "u2" },
              user: { id: "u2" },
              source: "bearer",
              expiresAt: null,
            }
          : { kind: "invalid", error: dbError("unauthorized", "bad") };
      },
    };

    const error = await testAuthResolver(resolver, {
      invalid: [request("bad")],
      valid: [
        { request: request("user"), userId: "u1" },
        { request: request("throw") },
      ],
    }).catch((cause: unknown) => cause);

    expect((error as ConformanceError).report.checks.at(-1)).toEqual({
      name: "resolves valid credentials",
      ok: false,
      message: "expected user u1",
    });

    const thrown = await testAuthResolver(resolver, {
      invalid: [request("throw")],
      unrelated: new Request("https://example.com/other"),
    }).catch((cause: unknown) => cause);

    expect(
      (thrown as ConformanceError).report.checks.find((check) => !check.ok),
    ).toEqual({
      name: "fails closed on invalid credentials",
      ok: false,
      message: "resolve() threw: offline",
    });
    expect(await failures(testAuthResolver(resolver, { invalid: [] }))).toEqual(
      ["fails closed on invalid credentials"],
    );
  });
});

describe("testGeneratorPlugin imports", () => {
  it("hands generators relative import paths and default inputs", async () => {
    const seen: string[] = [];

    const generator: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "imports",
      generate: (input) => {
        seen.push(
          relativeImport("src/lib/db.ts", "src/lib/schema.ts"),
          relativeImport("src/lib/db.ts", "src/gen/types.ts"),
          relativeImport("a/b.ts", "c.ts"),
        );

        return [{ path: "out.ts", contents: input.config.output }];
      },
    };

    await testGeneratorPlugin(generator, { meta: schema.meta });

    expect(seen.slice(0, 3)).toEqual([
      "./schema.ts",
      "../gen/types.ts",
      "../c.ts",
    ]);
  });

  it("checks the validators file, the options and the clone of a plugin", async () => {
    const base = { apiVersion: 3, version: "1.0.0", name: "plugin" } as const;

    await testGeneratorPlugin(
      {
        ...base,
        provides: ["validators"],
        generate: () => [
          { path: "v.ts", contents: "export const validators = {};" },
        ],
      },
      { meta: schema.meta, runtime: "../src/index.ts" },
    );

    expect(
      await failures(
        testGeneratorPlugin(
          {
            ...base,
            provides: ["validators"],
            generate: () => [{ path: "v.ts", contents: "export {};" }],
          },
          { meta: schema.meta },
        ),
      ),
    ).toEqual(["writes the validators first when it provides them"]);

    expect(
      await failures(
        testGeneratorPlugin(
          { ...base, pure: true, options: { big: 1n }, generate: () => [] },
          { meta: schema.meta },
        ),
      ),
    ).toEqual(["gives the same files from the cache as from a fresh run"]);
  });

  it("fails generators that return no array or bad file shapes", async () => {
    const bad: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "bad",
      generate: () => [{ path: "/abs.ts", contents: "" }],
    };

    expect(
      await failures(testGeneratorPlugin(bad, { meta: schema.meta })),
    ).toEqual(["writes files inside the project"]);

    const windows: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "windows",
      generate: () => [{ path: "C:\\x.ts", contents: "" }],
    };

    expect(
      await failures(testGeneratorPlugin(windows, { meta: schema.meta })),
    ).toEqual(["writes files inside the project"]);

    const malformed: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "malformed",
      generate: () => [{ path: 1, contents: "" }] as never,
    };

    expect(
      await failures(testGeneratorPlugin(malformed, { meta: schema.meta })),
    ).toContain("writes files inside the project");
  });

  it("passes a frozen model built from meta and fails unknown API versions", async () => {
    let model: GeneratorInput["model"] | undefined;

    const reader: Generator = {
      apiVersion: 3,
      version: "1.0.0",
      name: "reader",
      generate: (input) => {
        model = input.model;

        return [];
      },
    };

    await testGeneratorPlugin(reader, { meta: schema.meta });

    expect(model?.tables.map((table) => table.key)).toEqual(
      Object.keys(schema.meta.tables),
    );
    expect(Object.isFrozen(model?.tables[0]?.columns[0])).toBe(true);

    const future = { ...reader, apiVersion: 4 } as unknown as Generator;

    expect(
      await failures(testGeneratorPlugin(future, { meta: schema.meta })),
    ).toEqual(["targets generator API 3 and declares a version"]);

    const old = { name: "old", generate: () => [] } as unknown as Generator;

    expect(
      await failures(testGeneratorPlugin(old, { meta: schema.meta })),
    ).toEqual(["targets generator API 3 and declares a version"]);
  });
});

describe("testFieldPack", () => {
  const pack = {
    apiVersion: 1,
    key: "neutral",
    version: 1,
    subjects: { company: [{ key: "badge", label: "Badge", type: "text" }] },
  } as const;

  it("passes a valid pack", async () => {
    await testFieldPack(pack, { subjects: ["company"] });
  });

  it("fails an unregistered subject type, a duplicate key and an old API", async () => {
    const broken = {
      ...pack,
      apiVersion: 3,
      subjects: {
        other: [
          { key: "a", label: "A", type: "text" },
          { key: "a", label: "A", type: "text" },
        ],
      },
    };

    expect(
      await failures(
        // SAFETY: the kit checks packs written for another API version.
        testFieldPack(broken as never, { subjects: ["company"] }),
      ),
    ).toEqual([
      "targets field pack API v1",
      "uses valid, unique field keys and known types",
      "passes defineFieldPack",
      "names only registered subject types",
    ]);
  });
});
