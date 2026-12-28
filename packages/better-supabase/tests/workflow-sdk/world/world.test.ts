import type * as WorkflowWorld from "@workflow/world";
import type { Pool } from "pg";

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { parseHeaders } from "../../../src/workflow-sdk/world/env.ts";

const inner = vi.fn(
  async (_request: Request): Promise<Response> =>
    new Response("{}", { status: 200 }),
);

const baseClose = vi.fn(async () => undefined);
const created: Record<string, unknown>[] = [];
const reenqueue = vi.fn(async () => undefined);

const createEvent = vi.fn(
  async (runId: unknown, _data: unknown): Promise<unknown> => ({
    run: { runId },
  }),
);

vi.mock("@workflow/world-postgres", () => ({
  createWorld: (config: Record<string, unknown>) => ({
    ...(created.push(config), {}),
    runs: { waitForTerminalStatus: async () => undefined },
    events: { subscribe: () => () => undefined, create: createEvent },
    streams: { get: async () => new ReadableStream(), list: async () => [] },
    createQueueHandler: () => inner,
    close: baseClose,
  }),
}));

vi.mock("@workflow/world", async (importOriginal) => ({
  ...(await importOriginal<typeof WorkflowWorld>()),
  reenqueueActiveRuns: reenqueue,
}));

const drift = vi.hoisted(() => ({
  check: undefined as (() => Promise<void>) | undefined,
  calls: 0,
}));

// The real check runs unless a test sets `drift.check`.
vi.mock(
  import("../../../src/workflow-sdk/world/drift.ts"),
  async (importOriginal) => {
    const original = await importOriginal();

    return {
      ...original,
      assertWorldMigrations: (dir?: string) => {
        drift.calls += 1;

        return drift.check === undefined
          ? original.assertWorldMigrations(dir)
          : drift.check();
      },
    };
  },
);

const {
  createSupabaseWorld,
  createWorld,
  WORKFLOW_WORLD_PROTOCOL,
  worldOptionsFromEnv,
} = await import("../../../src/workflow-sdk/world/index.ts");

const { usesTransactionPooler } =
  await import("../../../src/postgres/pooler.ts");

const { deriveRunKey, parseMasterKey, signDelivery, verifyDelivery } =
  await import("../../../src/workflow-sdk/world/crypto.ts");

const { isServerless, resolveFlowUrl } =
  await import("../../../src/workflow-sdk/world/env.ts");

interface Query {
  readonly fn: string;
  readonly params: readonly unknown[];
}

/** The options of a pool on a session connection. */
const POOL_OPTIONS = { connectionString: "postgres://u:p@db.test:5432/db" };

/** A pool whose functions answer from `replies`, keyed by function name. */
function fakePool(replies: Record<string, (params: unknown[]) => unknown[]>): {
  pool: Pool;
  queries: Query[];
} {
  const queries: Query[] = [];

  const query = vi.fn(async (text: string, params: unknown[] = []) => {
    const fn = text.includes("vault.decrypted_secrets")
      ? "vault"
      : (/"?([a-z_]+)"?\(/.exec(text.replace(/^select \* from /, ""))?.[1] ??
        "");

    queries.push({ fn, params });
    const reply = replies[fn];

    return { rows: reply === undefined ? [] : reply(params) };
  });

  const end = vi.fn(async () => undefined);

  // SAFETY: the World only reads options and calls query and end on its pool.
  return {
    pool: { query, end, options: POOL_OPTIONS } as unknown as Pool,
    queries,
  };
}

/** A pool that answers nothing, with the `options` a `pg.Pool` keeps. */
function poolWith(options: Record<string, unknown> | undefined): Pool {
  // SAFETY: the World only reads options and calls query and end on its pool.
  return {
    query: async () => ({ rows: [] }),
    end: async () => undefined,
    ...(options === undefined ? {} : { options }),
  } as unknown as Pool;
}

function stored(attempt = 1, extra: Record<string, unknown> = {}) {
  return {
    queueName: "__wkf_workflow_test",
    messageId: "msg_1",
    attempt,
    body: Buffer.from(JSON.stringify({ runId: "wrun_1" })).toString("base64"),
    headers: { "x-custom": "1" },
    ...extra,
  };
}

const ENV_KEYS = [
  "WORKFLOW_FLOW_URL",
  "WORKFLOW_LOCAL_BASE_URL",
  "PORT",
] as const;

const saved: Record<string, string | undefined> = {};

beforeEach(() => {
  for (const key of ENV_KEYS) {
    saved[key] = process.env[key];
    delete process.env[key];
  }

  inner.mockClear();
  reenqueue.mockClear();
  drift.check = undefined;
  drift.calls = 0;
});

afterEach(() => {
  vi.unstubAllEnvs();

  for (const key of ENV_KEYS) {
    if (saved[key] === undefined) {
      delete process.env[key];
    } else {
      process.env[key] = saved[key];
    }
  }

  vi.unstubAllGlobals();
});

describe("delivery signatures", () => {
  it("verifies its own signature within five minutes", async () => {
    const now = 1_760_000_000_000;
    const header = await signDelivery("s", "q:1:1", "{}", now);

    expect(header).toMatch(/^t=1760000000,v1=[0-9a-f]{64}$/);
    expect(await verifyDelivery("s", header, "q:1:1", "{}", now)).toBe(true);
    expect(
      await verifyDelivery("s", header, "q:1:1", "{}", now + 299_000),
    ).toBe(true);
    expect(
      await verifyDelivery("s", header, "q:1:1", "{}", now + 301_000),
    ).toBe(false);
    expect(await verifyDelivery("x", header, "q:1:1", "{}", now)).toBe(false);
    expect(await verifyDelivery("s", header, "q:1:2", "{}", now)).toBe(false);
    expect(await verifyDelivery("s", null, "", "{}", now)).toBe(false);
    expect(await verifyDelivery("s", "t=abc,v1=00", "", "{}", now)).toBe(false);
    expect(await verifyDelivery("s", "v1=00", "", "{}", now)).toBe(false);
  });

  it("matches the database's hmac over t.job.body", async () => {
    // hmac-sha256('1.j.b', 'k'), as extensions.hmac computes it.
    const header = await signDelivery("k", "j", "b", 1000);

    expect(header).toBe(
      `t=1,v1=${Buffer.from(
        await crypto.subtle.sign(
          "HMAC",
          await crypto.subtle.importKey(
            "raw",
            new TextEncoder().encode("k"),
            { name: "HMAC", hash: "SHA-256" },
            false,
            ["sign"],
          ),
          new TextEncoder().encode("1.j.b"),
        ),
      ).toString("hex")}`,
    );
  });
});

describe("encryption keys", () => {
  it("parses base64 and hex master keys of at least 32 bytes", () => {
    const hex = "ab".repeat(32);

    expect(parseMasterKey(hex)).toHaveLength(32);
    expect(parseMasterKey(Buffer.alloc(32, 1).toString("base64"))).toHaveLength(
      32,
    );
    expect(() => parseMasterKey("short")).toThrow("at least 32 bytes");
  });

  it("derives a different key per run", async () => {
    const master = new Uint8Array(32).fill(7);
    const a = await deriveRunKey(master, "wrun_a");
    const b = await deriveRunKey(master, "wrun_b");

    expect(a).toHaveLength(32);
    expect(Buffer.from(a).equals(Buffer.from(b))).toBe(false);
    expect(
      Buffer.from(await deriveRunKey(master, "wrun_a")).equals(Buffer.from(a)),
    ).toBe(true);
  });
});

describe("options", () => {
  it("resolves the flow route from options, then the environment", () => {
    expect(resolveFlowUrl("https://app.test/flow")).toBe(
      "https://app.test/flow",
    );
    expect(resolveFlowUrl()).toBe(
      "http://localhost:3000/.well-known/workflow/v1/flow",
    );

    vi.stubEnv("PORT", "4100");

    expect(resolveFlowUrl()).toBe(
      "http://localhost:4100/.well-known/workflow/v1/flow",
    );

    vi.stubEnv("WORKFLOW_LOCAL_BASE_URL", "https://app.test/base/?x=1#h");

    expect(resolveFlowUrl()).toBe(
      "https://app.test/base/.well-known/workflow/v1/flow",
    );

    vi.stubEnv("WORKFLOW_FLOW_URL", "https://env.test/flow");

    expect(resolveFlowUrl()).toBe("https://env.test/flow");
  });

  it("reads the World options from the environment", () => {
    expect(
      worldOptionsFromEnv({
        DATABASE_URL: "postgres://d",
        SUPABASE_DB_URL: "postgres://s",
        WORKFLOW_DELIVERY: "pg_net",
        WORKFLOW_FLOW_URL: "https://f",
        WORKFLOW_DELIVERY_SECRET: "sec",
        WORKFLOW_ENCRYPTION_KEY: "key",
        WORKFLOW_DELIVERY_QUEUE: "q",
        WORKFLOW_QUEUE_NAMESPACE: "ns",
        WORKFLOW_POSTGRES_WORKER_CONCURRENCY: "5",
        WORKFLOW_POSTGRES_POLL_INTERVAL_MS: "x",
      }),
    ).toEqual({
      connectionString: "postgres://s",
      delivery: "pg_net",
      flowUrl: "https://f",
      deliverySecret: "sec",
      encryptionKey: "key",
      queue: "q",
      namespace: "ns",
      concurrency: 5,
    });
    expect(worldOptionsFromEnv({ WORKFLOW_POSTGRES_URL: "" })).toEqual({});
    expect(
      worldOptionsFromEnv({
        WORKFLOW_POSTGRES_MAX_CONNECTIONS: "20",
        WORKFLOW_POSTGRES_CONNECTION_TIMEOUT_MS: "5000",
        WORKFLOW_POSTGRES_IDLE_TIMEOUT_MS: "1000",
        WORKFLOW_POSTGRES_STATEMENT_TIMEOUT_MS: "60000",
        WORKFLOW_POSTGRES_IDLE_IN_TRANSACTION_TIMEOUT_MS: "0",
      }),
    ).toEqual({
      maxConnections: 20,
      connectionTimeout: 5000,
      idleTimeout: 1000,
      statementTimeout: 60_000,
    });
    expect(
      worldOptionsFromEnv({
        WORKFLOW_POSTGRES_MAX_POOL_SIZE: "8",
        WORKFLOW_POSTGRES_MAX_CONNECTIONS: "20",
      }),
    ).toEqual({ maxConnections: 8 });
    expect(() => worldOptionsFromEnv({ WORKFLOW_DELIVERY: "push" })).toThrow(
      'WORKFLOW_DELIVERY must be "poll", "pg_net" or "vercel-queue"',
    );
    expect(
      worldOptionsFromEnv({
        WORKFLOW_POSTGRES_ENABLE_INVOKE: "true",
        WORKFLOW_POSTGRES_SKIP_WORKERS: "0",
        WORKFLOW_POSTGRES_STREAM_FLUSH_INTERVAL_MS: "20",
        WORKFLOW_ENCRYPTION_KEYS: "ring",
        WORKFLOW_DELIVERY_HEADERS: '{"x-a":"b"}',
        WORKFLOW_RECOVER_AFTER_SECONDS: "30",
        WORKFLOW_POSTGRES_POLL_INTERVAL_MS: "15",
        WORKFLOW_POSTGRES_IDLE_IN_TRANSACTION_TIMEOUT_MS: "40",
        WORKFLOW_POSTGRES_CONNECTION: "transaction",
      }),
    ).toEqual({
      enableInvoke: true,
      skipWorkers: false,
      streamFlushIntervalMs: 20,
      encryptionKeys: "ring",
      deliveryHeaders: { "x-a": "b" },
      recoverAfter: 30,
      pollInterval: 15,
      idleInTransactionTimeout: 40,
      connection: "transaction",
    });
    expect(
      worldOptionsFromEnv({
        WORKFLOW_POSTGRES_ENABLE_INVOKE: "0",
        WORKFLOW_POSTGRES_SKIP_WORKERS: "true",
        WORKFLOW_POSTGRES_STREAM_FLUSH_INTERVAL_MS: "nope",
      }),
    ).toEqual({ enableInvoke: false, skipWorkers: true });
    expect(parseHeaders(undefined)).toBeUndefined();
    expect(parseHeaders("[]")).toBeUndefined();
    expect(parseHeaders("not json")).toBeUndefined();
    expect(parseHeaders('{"a":1}')).toBeUndefined();
    expect(parseHeaders("null")).toBeUndefined();
    expect(() =>
      worldOptionsFromEnv({ WORKFLOW_DELIVERY_HEADERS: "[]" }),
    ).toThrow("WORKFLOW_DELIVERY_HEADERS");
  });

  it("reports errors of idle pooled connections without throwing", async () => {
    const { pool } = fakePool({});
    let listener: ((error: Error) => void) | undefined;
    const errors: unknown[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: () => undefined,
      error: (_message: string, fields?: Readonly<Record<string, unknown>>) => {
        errors.push(fields?.["error"]);
      },
    };

    // SAFETY: the World attaches its listener through on("error").
    const watched = Object.assign(pool, {
      on: (_event: string, next: (error: Error) => void) => {
        listener = next;

        return watched;
      },
    }) as Pool;

    const world = createSupabaseWorld({ pool: watched, logger });

    expect(() => listener?.(new Error("Connection terminated"))).not.toThrow();
    expect(errors).toEqual([
      expect.objectContaining({ message: "Connection terminated" }),
    ]);

    await world.close();
  });

  it("names the protocol it speaks and builds from the environment", async () => {
    const entry = createRequire(import.meta.url).resolve("@workflow/world");

    const manifest: unknown = JSON.parse(
      readFileSync(join(dirname(entry), "..", "package.json"), "utf-8"),
    );

    expect(manifest).toMatchObject({ version: WORKFLOW_WORLD_PROTOCOL });

    const world = createWorld();

    expect(typeof world.queue).toBe("function");
    expect(world.queueAuthMode).toBe("skip");

    await world.close();
  });
});

describe("createSupabaseWorld", () => {
  it("stores messages in the jobs queue and polls them to the flow route", async () => {
    const jobs: unknown[] = [];

    const { pool, queries } = fakePool({
      enqueue_job: (params) => {
        jobs.push(JSON.parse(String(params[1])));

        return [{ enqueue_job: 1 }];
      },
      claim_jobs: () =>
        jobs
          .splice(0)
          .map((payload, index) => ({
            id: index + 1,
            attempts: 1,
            message: { payload },
          })),
      complete_job: () => [{ complete_job: true }],
      vault: () => [],
    });

    const fetch = vi.fn(async (_url: string, _init: RequestInit) =>
      Response.json({ timeoutSeconds: 5 }, { status: 200 }),
    );

    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/flow",
      deliverySecret: "sec",
      pollInterval: 10,
    });

    await world.close();

    const { messageId } = await world.queue(
      "__wkf_workflow_test",
      { runId: "wrun_1", bytes: new Uint8Array([0, 1]) } as never,
      { idempotencyKey: "k1", delaySeconds: 1.2, headers: { "x-h": "v" } },
    );

    expect(messageId).toMatch(/^msg_/);

    const enqueue = queries.find((query) => query.fn === "enqueue_job");

    expect(enqueue?.params.slice(2)).toEqual([2, 73, "k1", false]);

    expect(await world.deliverOnce()).toBe(1);

    const [url, init] = fetch.mock.calls[0]!;

    expect(url).toBe("https://app.test/flow");

    const headers = new Headers(init.headers);

    expect(headers.get("x-vqs-queue-name")).toBe("__wkf_workflow_test");
    expect(headers.get("x-vqs-message-attempt")).toBe("1");
    expect(headers.get("x-h")).toBe("v");
    expect(headers.get("x-bsb-signature")).toMatch(/^t=\d+,v1=/);
    // timeoutSeconds re-queues the message with `attempt` started over, so
    // core's 48-delivery cap counts retries, not hops.
    expect(jobs).toHaveLength(1);
    expect(jobs[0]).toMatchObject({ attempt: 1 });
    expect(queries.map((query) => query.fn)).toContain("complete_job");
  });

  it.each(["9", "10", "11"])(
    "declares no run serialization, rate limits or locks and mints spec 8 when spec %s is requested",
    async (requested) => {
      vi.stubEnv("WORKFLOW_SPEC_VERSION", requested);
      const world = createSupabaseWorld({ pool: fakePool({}).pool });

      expect(world.specVersion).toBe(8);

      expect(world.capabilities).toMatchObject({
        maxConcurrency: false,
        inBandFence: false,
        consumedThrough: false,
        batchOutcomeBarrier: false,
        rateLimits: false,
        rateEventsInBatch: false,
        locks: false,
        lockTicks: false,
      });

      await world.close();
      vi.unstubAllEnvs();
    },
  );

  it("delivers a prefix to its registered handler or route", async () => {
    const jobs: unknown[] = [];

    const { pool } = fakePool({
      enqueue_job: (params) => {
        jobs.push(JSON.parse(String(params[1])));

        return [{ enqueue_job: 1 }];
      },
      claim_jobs: () =>
        jobs
          .splice(0)
          .map((payload, index) => ({
            id: index + 1,
            attempts: 1,
            message: { payload },
          })),
      complete_job: () => [{ complete_job: true }],
      vault: () => [],
    });

    const fetch = vi.fn(async (_url: string | URL, _init: RequestInit) =>
      Response.json({}, { status: 200 }),
    );

    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/.well-known/workflow/v1/flow",
      deliverySecret: "sec",
    });

    await world.close();

    const handler = vi.fn(async (_req: Request) => Response.json({}));
    world.registerHandler?.("__agent_wkf_workflow_", handler);
    world.registerRoute?.("__jobs_wkf_workflow_", "/api/jobs/queue");

    await world.queue("__agent_wkf_workflow_a", { runId: "r1" });
    await world.queue("__jobs_wkf_workflow_b", { runId: "r2" });
    await world.queue("__wkf_workflow_c", { runId: "r3" });

    expect(await world.deliverOnce()).toBe(3);

    expect(handler).toHaveBeenCalledOnce();
    expect(handler.mock.calls[0]![0].headers.get("x-vqs-queue-name")).toBe(
      "__agent_wkf_workflow_a",
    );
    expect(fetch.mock.calls.map(([url]) => String(url)).toSorted()).toEqual([
      "https://app.test/.well-known/workflow/v1/flow",
      "https://app.test/api/jobs/queue",
    ]);
    expect(() =>
      world.registerRoute?.("__x_wkf_workflow_", "https://evil.test/"),
    ).toThrow("must be an absolute path");
  });

  it("polls in the background once a message is queued, and survives a failed claim", async () => {
    const jobs: unknown[] = [];
    let claims = 0;

    const { pool, queries } = fakePool({
      enqueue_job: (params) => {
        jobs.push(JSON.parse(String(params[1])));

        return [{ enqueue_job: 1 }];
      },
      claim_jobs: () => {
        claims += 1;

        if (claims === 1) {
          throw new Error("claim failed");
        }

        return jobs
          .splice(0)
          .map((payload, index) => ({
            id: index + 1,
            attempts: 1,
            message: { payload },
          }));
      },
      complete_job: () => [{ complete_job: true }],
      vault: () => [],
    });

    const fetch = vi.fn(async () => new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/flow",
      deliverySecret: "sec",
      pollInterval: 5,
    });

    await world.queue("__wkf_workflow_test", { runId: "wrun_1" });
    await vi.waitFor(() => {
      expect(queries.map((query) => query.fn)).toContain("complete_job");
    });

    expect(fetch).toHaveBeenCalledOnce();
    expect(claims).toBeGreaterThan(1);

    await world.close();
  });

  it("fails a job the route refuses, or that is not a workflow message", async () => {
    const { pool, queries } = fakePool({
      claim_jobs: () => [
        { id: 1, attempts: 2, message: { payload: stored(1) } },
        { id: 2, attempts: 1, message: { payload: { nope: true } } },
      ],
      fail_job: () => [{ fail_job: "retry" }],
      vault: () => [],
    });

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response("boom", { status: 500 })),
    );
    const world = createSupabaseWorld({ pool, flowUrl: "https://app.test/f" });

    expect(await world.deliverOnce()).toBe(2);

    const fails = queries.filter((query) => query.fn === "fail_job");

    expect(fails.map((query) => query.params[3])).toEqual(
      expect.arrayContaining([
        "Flow route answered 500: boom",
        "Not a workflow message",
      ]),
    );

    await world.close();
  });

  it("fails a job when the route can't be reached", async () => {
    const { pool, queries } = fakePool({
      claim_jobs: () => [
        { id: 1, attempts: 1, message: { payload: stored() } },
      ],
      fail_job: () => [],
      vault: () => [],
    });

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw new Error("refused");
      }),
    );
    const world = createSupabaseWorld({ pool, flowUrl: "https://app.test/f" });
    await world.deliverOnce();

    expect(queries.find((query) => query.fn === "fail_job")?.params[3]).toBe(
      "refused",
    );

    await world.close();
  });

  it("enqueues a batch in one statement and reports a failed one per message", async () => {
    const { pool, queries } = fakePool({ enqueue_job: () => [] });
    const world = createSupabaseWorld({ pool, delivery: "pg_net" });

    const results = await world.queueBatch!("__wkf_step_x", [
      { message: { a: 1 } as never, opts: { idempotencyKey: "k" } },
      { message: { a: 2 } as never, opts: { delaySeconds: 3 } },
    ]);

    expect(results.map((result) => result.messageId)).toEqual([
      expect.stringMatching(/^msg_/),
      expect.stringMatching(/^msg_/),
    ]);
    expect(queries.map((query) => query.fn)).toEqual([
      "enqueue_job",
      "dispatch_workflow_deliveries",
    ]);

    const [, max, payloads, delays, keys] = queries[0]!.params as [
      string,
      number,
      string[],
      number[],
      string[],
    ];

    expect(max).toBe(73);
    expect(payloads).toHaveLength(2);
    expect(delays).toEqual([0, 3]);
    expect(keys[0]).toBe("k");
    expect(JSON.parse(payloads[0]!)).toMatchObject({
      queueName: "__wkf_step_x",
      attempt: 1,
      createdAt: expect.any(String),
    });
    expect(await world.queueBatch!("__wkf_step_x", [])).toEqual([]);

    const failing = {
      query: vi.fn(async () => {
        throw new Error("full");
      }),
      end: vi.fn(async () => undefined),
      options: POOL_OPTIONS,
    };

    // SAFETY: the World only reads options and calls query and end on its pool.
    const broken = createSupabaseWorld({ pool: failing as unknown as Pool });

    expect(
      await broken.queueBatch!("__wkf_step_x", [
        { message: { a: 1 } as never },
      ]),
    ).toEqual([{ messageId: null, error: "full", retryable: true }]);

    await broken.close();
    await world.close();
  });

  it("sends the delivery count and creation time to the flow route", async () => {
    const created = "2026-11-03T10:00:00.000Z";

    const { pool } = fakePool({
      claim_jobs: () => [
        {
          id: 1,
          attempts: 3,
          message: { payload: stored(1, { createdAt: created }) },
        },
        { id: 2, attempts: 1, message: { payload: stored(1) } },
      ],
      complete_job: () => [],
      vault: () => [],
    });

    const fetch = vi.fn(async (_url: string, _init: RequestInit) =>
      Response.json({}),
    );

    vi.stubGlobal("fetch", fetch);
    const world = createSupabaseWorld({ pool, flowUrl: "https://app.test/f" });
    await world.deliverOnce();
    const first = new Headers(fetch.mock.calls[0]![1].headers);
    const second = new Headers(fetch.mock.calls[1]![1].headers);

    expect(first.get("x-vqs-message-delivery-count")).toBe("3");
    expect(first.get("x-vqs-message-attempt")).toBe("3");
    expect(first.get("x-vqs-message-created-at")).toBe(created);
    expect(second.get("x-vqs-message-created-at")).toBeNull();

    await world.close();
  });

  it("calls onDeadLetter once when fail_job dead-letters a message", async () => {
    const { pool } = fakePool({
      claim_jobs: () => [
        { id: 9, attempts: 73, message: { payload: stored(1) } },
        { id: 10, attempts: 2, message: { payload: stored(1) } },
      ],
      fail_job: (params) => [
        { fail_job: String(params[1]) === "9" ? "dead" : "queued" },
      ],
      vault: () => [],
    });

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response("no", { status: 500 })),
    );

    const seen: unknown[] = [];
    const errors: string[] = [];

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/f",
      logger: {
        debug: () => undefined,
        info: () => undefined,
        warn: () => undefined,
        error: (message) => errors.push(message),
      },
      onDeadLetter: (info) => {
        seen.push(info);
        throw new Error("hook broke");
      },
    });

    await world.deliverOnce();

    expect(seen).toEqual([
      {
        jobId: "9",
        attempts: 73,
        error: "Flow route answered 500: no",
        queueName: "__wkf_workflow_test",
        messageId: "msg_1",
        runId: "wrun_1",
      },
    ]);
    expect(errors).toEqual([
      "A workflow message was dead-lettered",
      "onDeadLetter threw",
    ]);

    await world.close();
  });

  it("dead-letters messages whose body names no run", async () => {
    const bodies = [
      Buffer.from("not json").toString("base64"),
      Buffer.from(JSON.stringify({ runId: 5 })).toString("base64"),
      Buffer.from(JSON.stringify({ other: true })).toString("base64"),
    ];

    const { pool } = fakePool({
      claim_jobs: () =>
        bodies.map((body, index) => ({
          id: index + 1,
          attempts: 73,
          message: { payload: stored(1, { body }) },
        })),
      fail_job: () => [{ fail_job: "dead" }],
      vault: () => [],
    });

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response("no", { status: 500 })),
    );

    const seen: { runId?: string | undefined }[] = [];

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/f",
      logger: {
        debug: () => undefined,
        info: () => undefined,
        warn: () => undefined,
        error: () => undefined,
      },
      onDeadLetter: (info) => {
        seen.push(info);
      },
    });

    await world.deliverOnce();

    expect(seen.map((info) => info.runId)).toEqual([
      undefined,
      undefined,
      undefined,
    ]);

    await world.close();
  });

  it("warns about the transaction pooler and passes the 5.1 options on", async () => {
    const warnings: string[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: (message: string) => warnings.push(message),
      error: () => undefined,
    };

    expect(
      usesTransactionPooler("postgres://u:p@aws.pooler.supabase.com:6543/db"),
    ).toBe(true);
    expect(usesTransactionPooler("postgres://u:p@h:5432/db")).toBe(false);
    expect(usesTransactionPooler("not a url")).toBe(false);
    expect(usesTransactionPooler(undefined)).toBe(false);

    const world = createSupabaseWorld({
      connectionString: "postgres://u:p@aws.pooler.supabase.com:6543/db",
      logger,
      enableInvoke: true,
      streamFlushIntervalMs: 0,
    });

    expect(warnings).toHaveLength(0);
    expect(created.at(-1)).toMatchObject({
      enableInvoke: true,
      streamFlushIntervalMs: 0,
    });

    await world.close();

    const session = createSupabaseWorld({
      connectionString: "postgres://u:p@aws.pooler.supabase.com:6543/db",
      connection: "session",
      logger,
    });

    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("LISTEN");
    expect(created.at(-1)).toMatchObject({ streamFlushIntervalMs: 20 });

    await session.close();

    const { pool } = fakePool({});
    createSupabaseWorld({ pool, logger });

    expect(warnings).toHaveLength(1);
  });

  it("detects the transaction pooler on a pool the caller supplies", () => {
    const warnings: string[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: (message: string) => warnings.push(message),
      error: () => undefined,
    };

    const pooler = "postgres://u:p@aws.pooler.supabase.com:6543/db";
    const direct = "postgres://u:p@db.test:5432/db";

    const byUrl = createSupabaseWorld({
      pool: poolWith({ connectionString: pooler }),
      logger,
    });

    expect(byUrl.events).not.toHaveProperty("subscribe");
    expect(byUrl.runs).not.toHaveProperty("waitForTerminalStatus");

    const byPort = createSupabaseWorld({
      pool: poolWith({ host: "aws.pooler.supabase.com", port: 6543 }),
      logger,
    });

    expect(byPort.events).not.toHaveProperty("subscribe");

    const session = createSupabaseWorld({
      pool: poolWith({ host: "db.test", port: 5432 }),
      logger,
    });

    expect(session.events).toHaveProperty("subscribe");

    // The environment's URL describes the World's own pool, not this one.
    vi.stubEnv("WORKFLOW_POSTGRES_URL", pooler);

    const besideEnv = createSupabaseWorld({
      pool: poolWith({ connectionString: direct }),
      logger,
    });

    expect(besideEnv.events).toHaveProperty("subscribe");
    expect(warnings).toHaveLength(0);

    createSupabaseWorld({
      pool: poolWith({ connectionString: pooler }),
      connection: "session",
      logger,
    });

    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("LISTEN");
  });

  it("needs connection with a pool whose options name no server", () => {
    expect(() => createSupabaseWorld({ pool: poolWith(undefined) })).toThrow(
      TypeError,
    );
    expect(() => createSupabaseWorld({ pool: poolWith({ max: 4 }) })).toThrow(
      /pass `connection`/u,
    );

    const session = createSupabaseWorld({
      pool: poolWith(undefined),
      connection: "session",
    });

    const transaction = createSupabaseWorld({
      pool: poolWith({ max: 4 }),
      connection: "transaction",
    });

    expect(session.events).toHaveProperty("subscribe");
    expect(transaction.events).not.toHaveProperty("subscribe");
  });

  it("serves streams by polling and leaves the LISTEN-only hooks out in transaction mode", async () => {
    const { pool } = fakePool({});
    const session = createSupabaseWorld({ pool });

    const transaction = createSupabaseWorld({
      pool,
      connection: "transaction",
    });

    expect(session.events).toHaveProperty("subscribe");
    expect(session.runs).toHaveProperty("waitForTerminalStatus");
    expect(transaction.events).not.toHaveProperty("subscribe");
    expect(transaction.runs).not.toHaveProperty("waitForTerminalStatus");
    expect(transaction.streams).toHaveProperty("list");

    await session.close();
    await transaction.close();
  });

  it("detects the connection kind and the serverless pool size", () => {
    vi.stubEnv("WORKFLOW_POSTGRES_CONNECTION", "transaction");

    expect(
      worldOptionsFromEnv({ WORKFLOW_POSTGRES_CONNECTION: "session" }),
    ).toMatchObject({ connection: "session" });
    expect(() =>
      worldOptionsFromEnv({ WORKFLOW_POSTGRES_CONNECTION: "pooled" }),
    ).toThrow("session");
    expect(isServerless({ VERCEL: "1" })).toBe(true);
    expect(isServerless({ AWS_LAMBDA_FUNCTION_NAME: "f" })).toBe(true);
    expect(isServerless({})).toBe(false);
  });

  it("warns once at startup when production has no encryption key", async () => {
    const warnings: string[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: (message: string) => warnings.push(message),
      error: () => undefined,
    };

    vi.stubEnv("NODE_ENV", "production");
    const { pool } = fakePool({ list_applied: () => [] });
    const bare = createSupabaseWorld({ pool, logger });
    await bare.start().catch(() => undefined);

    expect(warnings.some((message) => message.includes("unencrypted"))).toBe(
      true,
    );

    warnings.length = 0;

    const keyed = createSupabaseWorld({
      pool,
      logger,
      encryptionKey: Buffer.alloc(32, 7).toString("base64"),
    });

    await keyed.start().catch(() => undefined);

    expect(warnings.some((message) => message.includes("unencrypted"))).toBe(
      false,
    );

    vi.stubEnv("NODE_ENV", "test");
    const quiet = createSupabaseWorld({ pool, logger });
    await quiet.start().catch(() => undefined);

    expect(warnings).toHaveLength(0);
  });

  it("runs the start-up checks once, on the first message it queues", async () => {
    const warnings: string[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: (message: string) => warnings.push(message),
      error: () => undefined,
    };

    vi.stubEnv("NODE_ENV", "production");

    const { pool } = fakePool({ claim_jobs: () => [] });
    const world = createSupabaseWorld({ pool, logger, pollInterval: 10 });

    expect(drift.calls).toBe(0);

    await world.queue("__wkf_workflow_test", { runId: "wrun_1" });
    await world.queue("__wkf_workflow_test", { runId: "wrun_2" });

    await vi.waitFor(() => {
      expect(
        warnings.filter((message) => message.includes("unencrypted")),
      ).toHaveLength(1);
    });

    expect(drift.calls).toBe(1);

    await world.start();

    expect(drift.calls).toBe(1);
    expect(
      warnings.filter((message) => message.includes("unencrypted")),
    ).toHaveLength(1);
    // Queueing a message recovers nothing: only start() sends every open run
    // to the queue again.
    expect(reenqueue).toHaveBeenCalledOnce();

    await world.close();
  });

  it("logs migration drift found on the first message and still queues it", async () => {
    const errors: { message: string; meta: unknown }[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: () => undefined,
      error: (message: string, meta: unknown) => {
        errors.push({ message, meta });
      },
    };

    const failure = new Error("the installed migrations differ");

    drift.check = () => Promise.reject(failure);

    const { pool, queries } = fakePool({ claim_jobs: () => [] });
    const world = createSupabaseWorld({ pool, logger, pollInterval: 10 });

    await expect(
      world.queue("__wkf_workflow_test", { runId: "wrun_1" }),
    ).resolves.toMatchObject({ messageId: expect.stringMatching(/^msg_/u) });

    await world.queue("__wkf_workflow_test", { runId: "wrun_2" });

    await vi.waitFor(() => {
      expect(errors).toHaveLength(1);
    });

    expect(errors[0]).toMatchObject({
      message: expect.stringContaining("start-up check"),
      meta: { error: failure },
    });
    expect(queries.filter((query) => query.fn === "enqueue_job")).toHaveLength(
      2,
    );
    await expect(world.start()).rejects.toBe(failure);
    expect(drift.calls).toBe(1);
    expect(reenqueue).not.toHaveBeenCalled();

    await world.close();
  });

  it("derives each run's key from the ring entry that was active at its creation", async () => {
    const { pool } = fakePool({});

    const ring = JSON.stringify([
      { id: "a", key: Buffer.alloc(32, 1).toString("base64") },
      {
        id: "b",
        key: Buffer.alloc(32, 2).toString("base64"),
        from: "2026-06-01T00:00:00Z",
      },
    ]);

    const world = createSupabaseWorld({ pool, encryptionKeys: ring });
    const old = "wrun_01K0000000000000000000000";
    const fresh = "wrun_01KZZZZZZZZZZZZZZZZZZZZZZZ";

    expect(await world.getEncryptionKeyForRun!(old)).toEqual(
      await deriveRunKey(Buffer.alloc(32, 1), old),
    );
    expect(await world.getEncryptionKeyForRun!(fresh)).toEqual(
      await deriveRunKey(Buffer.alloc(32, 2), fresh),
    );

    await world.close();
  });

  it("remembers the key id stored on a run", async () => {
    const seen: string[] = [];

    const query = vi.fn(async (text: string) => {
      seen.push(text);

      return { rows: text.includes("attributes->>") ? [{ id: "a" }] : [] };
    });

    const pool = {
      query,
      end: async () => undefined,
      options: POOL_OPTIONS,
    } as unknown as Pool;

    const ring = JSON.stringify([
      { id: "a", key: Buffer.alloc(32, 1).toString("base64") },
      {
        id: "b",
        key: Buffer.alloc(32, 2).toString("base64"),
        from: "2026-06-01T00:00:00Z",
      },
    ]);

    const world = createSupabaseWorld({ pool, encryptionKeys: ring });
    const runId = "wrun_01K0000000000000000000000";
    const first = await world.getEncryptionKeyForRun!(runId);

    expect(await world.getEncryptionKeyForRun!(runId)).toEqual(first);
    expect(seen.filter((text) => text.includes("attributes->>"))).toHaveLength(
      1,
    );

    await world.close();
  });

  it("shares one World per connection and namespace, and forgets it on close", async () => {
    vi.stubEnv("WORKFLOW_POSTGRES_URL", "postgres://u:p@h:5432/one");
    const first = createWorld();

    expect(createWorld()).toBe(first);

    vi.stubEnv("WORKFLOW_QUEUE_NAMESPACE", "other");
    const other = createWorld();

    expect(other).not.toBe(first);

    await first.close();
    vi.stubEnv("WORKFLOW_QUEUE_NAMESPACE", "");
    const again = createWorld();

    expect(again).not.toBe(first);

    await again.close();
    await other.close();
  });

  it("fails start() when the installed migrations differ from the DDL", async () => {
    const { pool } = fakePool({ claim_jobs: () => [] });
    const world = createSupabaseWorld({ pool });

    await expect(world.start()).resolves.toBeUndefined();

    await world.close();
  });

  it("verifies signed deliveries from pg_net and settles their job", async () => {
    const { pool, queries } = fakePool({
      vault: (params) =>
        params[0] === "workflow_delivery_secret" ? [{ secret: "sec" }] : [],
      complete_job: () => [],
      fail_job: () => [],
      extend_job_lease: () => [],
    });

    const world = createSupabaseWorld({ pool, delivery: "pg_net" });
    const handler = world.createQueueHandler("__wkf_workflow_", async () => {});
    const body = JSON.stringify(stored(1));
    const job = "workflow_deliveries:7:1";
    const signed = await signDelivery("sec", job, body);

    const request = (headers: Record<string, string>, text = body) =>
      new Request("https://app.test/flow", {
        method: "POST",
        headers,
        body: text,
      });

    const ok = await handler(
      request({ "x-bsb-job": job, "x-bsb-signature": signed }),
    );

    expect(ok.status).toBe(200);

    const forwarded = inner.mock.calls[0]![0];

    expect(forwarded.headers.get("x-vqs-message-id")).toBe("msg_1");
    expect(forwarded.headers.get("x-bsb-job")).toBeNull();
    expect(await forwarded.text()).toBe(JSON.stringify({ runId: "wrun_1" }));
    expect(
      queries.find((query) => query.fn === "complete_job")?.params,
    ).toEqual(["workflow_deliveries", "7", 1]);

    expect(
      (
        await handler(
          request({ "x-bsb-job": job, "x-bsb-signature": "t=1,v1=0" }),
        )
      ).status,
    ).toBe(401);

    const badJob = "other:x:1";

    expect(
      (
        await handler(
          request({
            "x-bsb-job": badJob,
            "x-bsb-signature": await signDelivery("sec", badJob, body),
          }),
        )
      ).status,
    ).toBe(400);
    expect((await handler(request({}))).status).toBe(401);

    const plain = await handler(
      request({ "x-bsb-signature": await signDelivery("sec", "", "{}") }, "{}"),
    );

    expect(plain.status).toBe(200);

    inner.mockRejectedValueOnce(new Error("crash"));

    await expect(
      handler(
        request({
          "x-bsb-job": job,
          "x-bsb-signature": await signDelivery("sec", job, body),
        }),
      ),
    ).rejects.toThrow("crash");
    expect(queries.filter((query) => query.fn === "fail_job")).toHaveLength(1);

    await world.close();
  });

  it("passes unsigned requests through in poll mode without a secret only in development and test", async () => {
    const unsigned = () =>
      new Request("https://app.test/flow", { method: "POST", body: "{}" });

    for (const mode of ["development", "test"]) {
      vi.stubEnv("NODE_ENV", mode);
      const { pool } = fakePool({ vault: () => [] });
      const world = createSupabaseWorld({ pool });
      const handler = world.createQueueHandler("__wkf_step_", async () => {});

      expect((await handler(unsigned())).status).toBe(200);

      await world.close();
    }

    for (const mode of ["production", ""]) {
      vi.stubEnv("NODE_ENV", mode);
      inner.mockClear();
      const { pool } = fakePool({ vault: () => [] });
      const world = createSupabaseWorld({ pool });
      const handler = world.createQueueHandler("__wkf_step_", async () => {});
      const response = await handler(unsigned());

      expect(response.status).toBe(401);
      expect(response.headers.get("content-type")).toBe(
        "application/problem+json",
      );
      expect(await response.json()).toMatchObject({
        code: "WORKFLOW_DELIVERY_REJECTED",
        detail: expect.stringContaining("WORKFLOW_DELIVERY_SECRET"),
      });
      expect(inner).not.toHaveBeenCalled();

      await world.close();
    }
  });

  it("derives run keys from the Vault key and re-enqueues active runs on start", async () => {
    const master = Buffer.alloc(32, 3).toString("base64");

    const { pool } = fakePool({
      vault: (params) =>
        params[0] === "workflow_encryption_key" ? [{ secret: master }] : [],
      claim_jobs: () => [],
    });

    const world = createSupabaseWorld({ pool, pollInterval: 10 });
    const key = await world.getEncryptionKeyForRun!("wrun_1");

    expect(key).toEqual(await deriveRunKey(parseMasterKey(master), "wrun_1"));
    expect(
      await world.getEncryptionKeyForRun!({ runId: "wrun_1" } as never),
    ).toEqual(key);

    await world.start();

    expect(reenqueue).toHaveBeenCalledOnce();

    await world.close();

    expect(baseClose).toHaveBeenCalledWith();

    const { pool: plain } = fakePool({ vault: () => [] });
    const open = createSupabaseWorld({ pool: plain });

    expect(await open.getEncryptionKeyForRun!("wrun_1")).toBeUndefined();

    await open.close();
  });

  it("starts without delivering anything with skipWorkers", async () => {
    const { pool, queries } = fakePool({
      vault: () => [],
      claim_jobs: () => [],
    });

    const world = createSupabaseWorld({
      pool,
      skipWorkers: true,
      pollInterval: 10,
    });

    expect(created.at(-1)).toMatchObject({ skipWorkers: true });

    await world.start();
    await world.queue("__wkf_workflow_test", { runId: "wrun_1" });
    await new Promise((resolve) => {
      setTimeout(resolve, 30);
    });

    expect(reenqueue).not.toHaveBeenCalled();
    expect(queries.map((query) => query.fn)).not.toContain("claim_jobs");
    expect(queries.map((query) => query.fn)).toContain("enqueue_job");

    await world.close();

    expect(
      worldOptionsFromEnv({ WORKFLOW_POSTGRES_SKIP_WORKERS: "1" }),
    ).toEqual({ skipWorkers: true });
  });

  it("points world-postgres's add_job at the workflow schema and runs purge backstops", async () => {
    const warnings: string[] = [];

    const logger = {
      debug: () => undefined,
      info: () => undefined,
      warn: (message: string) => warnings.push(message),
      error: () => undefined,
    };

    vi.stubEnv("GRAPHILE_WORKER_SCHEMA", "");

    const { pool, queries } = fakePool({
      vault: () => [],
      claim_jobs: () => [],
    });

    const world = createSupabaseWorld({ pool, logger });

    expect(process.env["GRAPHILE_WORKER_SCHEMA"]).toBe("workflow");

    await world.deliverOnce();

    expect(queries.map((query) => query.fn)).toContain(
      "workflow_purge_backstops",
    );

    await world.close();

    vi.stubEnv("GRAPHILE_WORKER_SCHEMA", "graphile_worker");
    const other = createSupabaseWorld({ pool, logger });

    expect(warnings).toEqual([
      expect.stringContaining("GRAPHILE_WORKER_SCHEMA"),
    ]);

    await other.close();
  });

  it("fails closed on an unreadable Vault and reads it again next time", async () => {
    let broken = true;
    const master = Buffer.alloc(32, 3).toString("base64");

    const { pool, queries } = fakePool({
      vault: (params) => {
        if (broken) {
          throw new Error("permission denied for schema vault");
        }

        if (params[0] === "workflow_encryption_keys") {
          return [];
        }

        return params[0] === "workflow_encryption_key"
          ? [{ secret: master }]
          : [{ secret: "sec" }];
      },
    });

    const world = createSupabaseWorld({ pool });

    await expect(world.getEncryptionKeyForRun!("wrun_1")).rejects.toThrow(
      "permission denied",
    );

    const handler = world.createQueueHandler("__wkf_step_", async () => {});

    const unsigned = () =>
      new Request("https://app.test/flow", { method: "POST", body: "{}" });

    const response = await handler(unsigned());

    expect(response.status).toBe(503);
    expect(inner).not.toHaveBeenCalled();

    broken = false;

    expect(await world.getEncryptionKeyForRun!("wrun_1")).toEqual(
      await deriveRunKey(parseMasterKey(master), "wrun_1"),
    );
    expect((await handler(unsigned())).status).toBe(401);

    const reads = queries.filter((query) => query.fn === "vault").length;
    await world.getEncryptionKeyForRun!("wrun_2");
    await handler(unsigned());

    expect(queries.filter((query) => query.fn === "vault")).toHaveLength(reads);

    await world.close();
  });

  it("fails a poll delivery whose secret can't be read, without posting it", async () => {
    const { pool, queries } = fakePool({
      claim_jobs: () => [
        { id: 1, attempts: 1, message: { payload: stored() } },
      ],
      fail_job: () => [],
      vault: () => {
        throw new Error("vault down");
      },
    });

    const fetch = vi.fn(async () => new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetch);
    const world = createSupabaseWorld({ pool, flowUrl: "https://app.test/f" });
    await world.deliverOnce();

    expect(fetch).not.toHaveBeenCalled();
    expect(queries.find((query) => query.fn === "fail_job")?.params[3]).toBe(
      "vault down",
    );

    await world.close();
  });

  it("aborts a delivery the flow route doesn't answer within the timeout", async () => {
    vi.useFakeTimers();

    try {
      const { pool, queries } = fakePool({
        claim_jobs: () => [
          { id: 1, attempts: 1, message: { payload: stored() } },
        ],
        fail_job: () => [],
        extend_job_lease: () => [],
        vault: () => [],
      });

      let seen: AbortSignal | undefined;
      vi.stubGlobal(
        "fetch",
        vi.fn(
          (_url: string, init: RequestInit) =>
            new Promise<Response>((_resolve, reject) => {
              seen = init.signal ?? undefined;
              init.signal?.addEventListener("abort", () => {
                reject(new Error("timed out"));
              });
            }),
        ),
      );

      const world = createSupabaseWorld({
        pool,
        flowUrl: "https://app.test/f",
        lease: 10,
        deliveryTimeout: 20,
      });

      const delivered = world.deliverOnce();
      await vi.advanceTimersByTimeAsync(19_000);

      expect(seen?.aborted).toBe(false);

      const extended = queries.filter(
        (query) => query.fn === "extend_job_lease",
      ).length;

      expect(extended).toBeGreaterThan(0);

      await vi.advanceTimersByTimeAsync(1000);
      await delivered;

      expect(seen?.aborted).toBe(true);
      expect(queries.find((query) => query.fn === "fail_job")?.params[3]).toBe(
        "timed out",
      );

      await vi.advanceTimersByTimeAsync(60_000);

      expect(
        queries.filter((query) => query.fn === "extend_job_lease"),
      ).toHaveLength(extended);

      await world.close();
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("delivery in poll and pg_net mode", () => {
  /** A pool that returns each enqueued message from the next claim. */
  function queuePool(
    extra: Record<string, (params: unknown[]) => unknown[]> = {},
  ) {
    const jobs: unknown[] = [];

    const made = fakePool({
      enqueue_job: (params) => {
        jobs.push(JSON.parse(String(params[1])));

        return [{ enqueue_job: 1 }];
      },
      claim_jobs: () =>
        jobs
          .splice(0)
          .map((payload, index) => ({
            id: index + 1,
            attempts: 1,
            message: { payload },
          })),
      complete_job: () => [{ complete_job: true }],
      vault: () => [],
      ...extra,
    });

    return made;
  }

  it("keeps the path prefix of the flow URL when it posts to a registered route", async () => {
    const { pool } = queuePool();

    const fetch = vi.fn(async (_url: string | URL, _init: RequestInit) =>
      Response.json({}),
    );

    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/app/.well-known/workflow/v1/flow",
      deliverySecret: "sec",
    });

    await world.close();
    world.registerRoute?.("__jobs_wkf_workflow_", "/api/jobs/queue");
    await world.queue("__jobs_wkf_workflow_b", { runId: "r2" });
    await world.deliverOnce();

    expect(String(fetch.mock.calls[0]![0])).toBe(
      "https://app.test/app/api/jobs/queue",
    );
  });

  it("adds the configured headers to a post and never replaces its own", async () => {
    const { pool } = queuePool();

    const fetch = vi.fn(async (_url: string | URL, _init: RequestInit) =>
      Response.json({}),
    );

    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/f",
      deliverySecret: "sec",
      deliveryHeaders: {
        "x-vercel-protection-bypass": "bypass",
        "x-vqs-queue-name": "spoofed",
      },
    });

    await world.close();
    await world.queue("__wkf_workflow_c", { runId: "r3" });
    await world.deliverOnce();

    const headers = new Headers(fetch.mock.calls[0]![1].headers);

    expect(headers.get("x-vercel-protection-bypass")).toBe("bypass");
    expect(headers.get("x-vqs-queue-name")).toBe("__wkf_workflow_c");
  });

  it("reads the extra headers from the Vault secret when no option sets them", async () => {
    const { pool } = queuePool({
      vault: (params) =>
        params[0] === "workflow_delivery_headers"
          ? [{ secret: '{"x-from-vault":"1"}' }]
          : [],
    });

    const fetch = vi.fn(async (_url: string | URL, _init: RequestInit) =>
      Response.json({}),
    );

    vi.stubGlobal("fetch", fetch);

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/f",
      deliverySecret: "sec",
    });

    await world.close();
    await world.queue("__wkf_workflow_c", { runId: "r3" });
    await world.deliverOnce();

    expect(
      new Headers(fetch.mock.calls[0]![1].headers).get("x-from-vault"),
    ).toBe("1");
  });

  it("asks pg_net to dispatch an undelayed message at once, and leaves a delayed one to the cron", async () => {
    const { pool, queries } = queuePool({
      dispatch_workflow_deliveries: () => [{ dispatch_workflow_deliveries: 1 }],
    });

    const world = createSupabaseWorld({ pool, delivery: "pg_net" });
    await world.queue("__wkf_workflow_c", { runId: "r" });
    await world.queue("__wkf_workflow_c", { runId: "r" }, { delaySeconds: 30 });

    expect(
      queries.filter((query) => query.fn === "dispatch_workflow_deliveries"),
    ).toHaveLength(1);

    await world.close();
  });

  it("leaves the cron to dispatch when the immediate dispatch fails", async () => {
    const { pool } = queuePool({
      dispatch_workflow_deliveries: () => {
        throw new Error("no pg_net");
      },
    });

    const world = createSupabaseWorld({ pool, delivery: "pg_net" });

    await expect(
      world.queue("__wkf_workflow_c", { runId: "r" }),
    ).resolves.toMatchObject({ messageId: expect.any(String) });

    await world.close();
  });

  it("wakes an idle poller when a message is queued", async () => {
    const claims = vi.fn();

    const { pool } = queuePool({
      claim_jobs: () => {
        claims();

        return [];
      },
    });

    const world = createSupabaseWorld({ pool, pollInterval: 60_000 });
    await world.queue("__wkf_workflow_c", { runId: "r" });
    await vi.waitFor(() => {
      expect(claims).toHaveBeenCalledOnce();
    });
    await world.queue("__wkf_workflow_c", { runId: "r" });
    await vi.waitFor(() => {
      expect(claims).toHaveBeenCalledTimes(2);
    });
    await world.close();
  });

  it("clears the wake-up a completed orchestrator delivery consumed, and keeps it for a wait or a step", async () => {
    const deliver = async (queueName: string, response: unknown) => {
      vi.stubGlobal(
        "fetch",
        vi.fn(async () => Response.json(response)),
      );

      const { pool, queries } = fakePool({
        claim_jobs: () => [
          {
            id: 1,
            attempts: 1,
            message: { payload: stored(1, { queueName }) },
          },
        ],
        complete_job: () => [{ complete_job: true }],
        vault: () => [],
      });

      const world = createSupabaseWorld({
        pool,
        flowUrl: "https://app.test/f",
      });

      await world.deliverOnce();
      await world.close();

      // The update is the one statement with the run id as its only parameter.
      return queries.some(
        (query) => query.params[0] === "wrun_1" && query.params.length === 1,
      );
    };

    expect(await deliver("__wkf_workflow_test", {})).toBe(true);
    expect(await deliver("__wkf_workflow_test", { timeoutSeconds: 5 })).toBe(
      false,
    );
    expect(await deliver("__wkf_step_test", {})).toBe(false);
  });

  it("sends again a wake-up a run has been owed for too long, once per window", async () => {
    const { pool, queries } = queuePool({
      // The fake pool names a query by its first call, which is now().
      now: () => [{ id: "wrun_9", name: "flow", spec_version: "3" }],
    });

    const world = createSupabaseWorld({
      pool,
      flowUrl: "https://app.test/f",
      recoverAfter: 60,
    });

    await world.close();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json({})),
    );
    await world.deliverOnce();

    const enqueued = queries.filter((query) => query.fn === "enqueue_job");

    expect(enqueued).toHaveLength(1);
    expect(String(enqueued[0]!.params[0])).toBe("workflow_deliveries");

    const message = JSON.parse(String(enqueued[0]!.params[1])) as {
      queueName: string;
      body: string;
    };

    expect(message.queueName).toBe("__wkf_workflow_flow");
    expect(JSON.parse(Buffer.from(message.body, "base64").toString())).toEqual({
      runId: "wrun_9",
      runSpecVersion: 3,
    });
    expect(String(enqueued[0]!.params[4])).toMatch(/^wake:wrun_9:\d+$/);
  });

  it("warns once when it polls on Vercel", () => {
    vi.stubEnv("VERCEL", "1");
    const warn = vi.fn();
    const { pool } = queuePool();

    createSupabaseWorld({
      pool,
      logger: { debug: vi.fn(), info: vi.fn(), warn, error: vi.fn() },
    });

    expect(warn).toHaveBeenCalledWith(
      expect.stringContaining('delivery: "vercel-queue"'),
    );
  });
});

describe("run key stamps", () => {
  const ring = JSON.stringify([
    { id: "a", key: Buffer.alloc(32, 1).toString("base64") },
  ]);

  const stamps = (queries: Query[]) =>
    queries.filter((query) => query.params[1] === "$bsb.key_id");

  it("stores the ring key id on a created run, and only on a created run", async () => {
    const { pool, queries } = fakePool({});
    const world = createSupabaseWorld({ pool, encryptionKeys: ring });

    await world.events.create("wrun_1", { eventType: "run_created" } as never);
    await world.events.create("wrun_1", { eventType: "step_started" } as never);
    createEvent.mockResolvedValueOnce({ run: { runId: 7 } });
    await world.events.create("wrun_2", { eventType: "run_created" } as never);
    createEvent.mockResolvedValueOnce(null);
    await world.events.create("wrun_3", { eventType: "run_created" } as never);
    await world.events.create("wrun_4", null as never);

    expect(stamps(queries).map((query) => query.params)).toEqual([
      ["wrun_1", "$bsb.key_id", "a"],
    ]);

    await world.close();
  });

  it("stamps nothing without a key ring", async () => {
    const { pool, queries } = fakePool({});
    const world = createSupabaseWorld({ pool });

    await world.events.create("wrun_1", { eventType: "run_created" } as never);

    expect(stamps(queries)).toEqual([]);

    await world.close();
  });

  it("logs a stamp that fails and still returns the event", async () => {
    const error = vi.fn();

    const query = vi.fn(async (text: string) => {
      if (text.includes("jsonb_build_object")) {
        throw new Error("down");
      }

      return { rows: [] };
    });

    // SAFETY: the World only calls query and end on its pool.
    const pool = {
      query,
      end: async () => undefined,
      options: POOL_OPTIONS,
    } as unknown as Pool;

    const world = createSupabaseWorld({
      pool,
      encryptionKeys: ring,
      logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error },
    });

    await expect(
      world.events.create("wrun_1", { eventType: "run_created" } as never),
    ).resolves.toEqual({ run: { runId: "wrun_1" } });
    expect(error).toHaveBeenCalledWith(
      "The run's encryption key id could not be stored",
      expect.anything(),
    );

    await world.close();
  });
});
