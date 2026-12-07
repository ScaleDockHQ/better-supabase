import { PostgrestClient } from "@supabase/postgrest-js";
import { describe, expect, it } from "vitest";

import type { Executor } from "../../src/core/executor.ts";
import type { PostgrestClientLike } from "../../src/index.ts";
import type { Operation } from "../../src/ir/types.ts";

import { createSupabase } from "../../src/core/define.ts";
import { resolveUrlLengthLimit } from "../../src/core/postgrest-executor.ts";
import { ok } from "../../src/core/result.ts";
import { postgrestExecutor } from "../../src/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

interface Call {
  readonly schema: string;
  readonly name: string;
  readonly args: unknown;
  readonly options: unknown;
  signal?: AbortSignal;
  select?: string;
}

function fakeClient(response: { data?: unknown; error?: unknown }) {
  const calls: Call[] = [];
  const schemaCalls: string[] = [];

  const scoped = (schema: string) => ({
    from: () => ({}),
    rpc: (name: string, args: unknown, options?: unknown) => {
      const call: Call = { schema, name, args, options };
      calls.push(call);

      const builder = Object.assign(Promise.resolve(response), {
        abortSignal: (signal: AbortSignal): unknown => {
          call.signal = signal;

          return builder;
        },
        select: (columns: string): unknown => {
          call.select = columns;

          return builder;
        },
      });

      return builder;
    },
  });

  const client = {
    ...scoped("public"),
    schema(schema: string) {
      schemaCalls.push(schema);

      return scoped(schema);
    },
  };

  // SAFETY: the executor only calls schema() and rpc() on this fake.
  return {
    client: client as unknown as PostgrestClientLike,
    calls,
    schemaCalls,
  };
}

describe("postgrestExecutor rpc", () => {
  it("builds one scoped client per schema and reuses it", async () => {
    const { client, calls, schemaCalls } = fakeClient({ data: "ok" });
    const executor = postgrestExecutor(client);
    const context = { schema: "api", errorMappers: [] };

    expect(await executor.rpc?.("a", {}, context)).toMatchObject({ ok: true });
    expect(await executor.rpc?.("b", {}, context)).toMatchObject({ ok: true });
    await executor.rpc?.("c", {}, { schema: "public", errorMappers: [] });

    expect(schemaCalls).toEqual(["api"]);
    expect(calls.map((call) => call.schema)).toEqual(["api", "api", "public"]);
  });

  it("sends GET arguments with objects as JSON", async () => {
    const { client, calls } = fakeClient({ data: "ok" });
    await postgrestExecutor(client).rpc?.(
      "search",
      { filter: { a: 1 }, tags: ["x"], limit: 2, empty: null },
      { schema: "public", get: true, errorMappers: [] },
    );

    expect(calls[0]?.args).toEqual({
      filter: '{"a":1}',
      tags: ["x"],
      limit: 2,
      empty: null,
    });
    expect(calls[0]?.options).toEqual({ get: true });
  });

  it("sends GET Date arguments as ISO 8601, inside objects too", async () => {
    const { client, calls } = fakeClient({ data: "ok" });
    const at = new Date("2026-10-21T07:10:00.123Z");

    await postgrestExecutor(client).rpc?.(
      "since",
      { at, range: { from: at }, days: [at] },
      { schema: "public", get: true, errorMappers: [] },
    );

    expect(calls[0]?.args).toEqual({
      at: "2026-10-21T07:10:00.123Z",
      range: '{"from":"2026-10-21T07:10:00.123Z"}',
      days: ["2026-10-21T07:10:00.123Z"],
    });
  });

  it("selects the listed columns, cast where asked", async () => {
    const { client, calls } = fakeClient({ data: [] });
    const executor = postgrestExecutor(client);

    await executor.rpc?.(
      "totals",
      {},
      {
        schema: "public",
        errorMappers: [],
        select: [{ column: "label" }, { column: "amount", cast: "text" }],
      },
    );
    await executor.rpc?.("plain", {}, { schema: "public", errorMappers: [] });

    expect(calls.map((call) => call.select)).toEqual([
      "label,amount::text",
      undefined,
    ]);
  });

  it("passes the signal and stops when it is already aborted", async () => {
    const { client, calls } = fakeClient({ data: "ok" });
    const executor = postgrestExecutor(client);
    const controller = new AbortController();

    await executor.rpc?.(
      "a",
      {},
      { schema: "public", signal: controller.signal, errorMappers: [] },
    );
    expect(calls[0]?.signal).toBe(controller.signal);

    controller.abort();

    const result = await executor.rpc?.(
      "a",
      {},
      { schema: "public", signal: controller.signal, errorMappers: [] },
    );

    expect(result).toMatchObject({ ok: false, error: { kind: "aborted" } });
    expect(calls).toHaveLength(1);
  });

  it("maps a PostgREST error", async () => {
    const { client } = fakeClient({
      error: { code: "42501", message: "permission denied" },
    });

    const result = await postgrestExecutor(client).rpc?.(
      "a",
      {},
      { schema: "public", errorMappers: [] },
    );

    expect(result).toMatchObject({ ok: false });
  });

  it("fails without rpc() on the client", async () => {
    // SAFETY: a client with from() only, as some custom clients are.
    const client = { from: () => ({}) } as unknown as PostgrestClientLike;

    const result = await postgrestExecutor(client).rpc?.(
      "a",
      {},
      { schema: "public", errorMappers: [] },
    );

    expect(result).toMatchObject({ ok: false });
  });
});

describe("postgrestExecutor request options", () => {
  const betterSupabase = createSupabase(schema);

  it("sends maxAffected as a strict Prefer on updateMany and deleteMany", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/2" },
    }));

    const db = betterSupabase.connect(client);
    await db.customers.update(
      { where: { status: "lead" } },
      { status: "active" },
      { maxAffected: 5 },
    );
    await db.customers.delete(
      { where: { status: "lead" } },
      { maxAffected: 2 },
    );

    for (const request of requests) {
      const prefer = request.headers.get("prefer") ?? "";
      expect(prefer).toContain("handling=strict");
    }

    expect(requests[0]?.headers.get("prefer")).toContain("max-affected=5");
    expect(requests[1]?.headers.get("prefer")).toContain("max-affected=2");
  });

  it("leaves Prefer alone without maxAffected", async () => {
    const { client, last } = capturingClient(() => ({ status: 204 }));
    await betterSupabase
      .connect(client)
      .customers.delete({ where: { status: "lead" } });
    expect(last().headers.get("prefer")).not.toContain("max-affected");
  });

  it("maps PGRST124 to max_affected with the limit", async () => {
    const { client } = capturingClient(() => ({
      status: 400,
      body: {
        code: "PGRST124",
        message: "Query result exceeds max-affected preference constraint",
        details: "The query affects 3 rows",
        hint: null,
      },
    }));

    const result = await betterSupabase
      .connect(client)
      .customers.delete({ where: { status: "lead" } }, { maxAffected: 2 });

    expect(result).toMatchObject({
      ok: false,
      error: {
        kind: "max_affected",
        status: 400,
        code: "PGRST124",
        maxAffected: 2,
        table: "customers",
      },
    });
  });

  it("refuses maxAffected before PostgREST 13 without a request", async () => {
    const { client, requests } = capturingClient();
    const old = createSupabase(schema, { postgrestVersion: "12.2" });

    const result = await old
      .connect(client)
      .customers.update(
        { where: { status: "lead" } },
        { status: "active" },
        { maxAffected: 1 },
      );

    expect(result).toMatchObject({
      ok: false,
      error: { kind: "invalid_request" },
    });
    expect(!result.ok && result.error.message).toContain("PostgREST 13");
    expect(requests).toHaveLength(0);
  });

  it("passes the count mode for { count } writes", async () => {
    const { client, last } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/7" },
    }));

    const result = await betterSupabase
      .connect(client)
      .customers.update(
        { where: { status: "lead" } },
        { status: "active" },
        { count: "planned" },
      );

    expect(last().headers.get("prefer")).toContain("count=planned");
    expect(result).toMatchObject({ ok: true, data: { count: 7 } });
  });

  it("sends defaultToNull=false as columns on createMany, true on request", async () => {
    const { client, requests } = capturingClient(() => ({ status: 201 }));
    const db = betterSupabase.connect(client);

    const rows = [
      { organizationId: "o", name: "a" },
      { organizationId: "o", name: "b", color: "red" as const },
    ];

    await db.tags.create(rows, { returning: false });
    await db.tags.create(rows, { returning: false, defaultToNull: true });

    expect(requests[0]?.headers.get("prefer")).toContain("missing=default");
    expect(requests[1]?.headers.get("prefer") ?? "").not.toContain(
      "missing=default",
    );
  });

  it("turns retries off per call and per connection", async () => {
    const retried: boolean[] = [];

    const builder = (): object => {
      const self: object = Object.assign(
        Promise.resolve({ data: [], error: null, count: null }),
        {
          select: () => self,
          filter: () => self,
          order: () => self,
          limit: () => self,
          abortSignal: () => self,
          retry: (enabled: boolean) => {
            retried.push(enabled);

            return self;
          },
        },
      );

      return self;
    };

    // SAFETY: the executor only calls from() and the builder methods above.
    const client = { from: builder } as unknown as PostgrestClientLike;
    await betterSupabase.connect(client).tags.list({ retry: false });
    await betterSupabase
      .connect(client, {}, { retry: false })
      .tags.list({ limit: 1 });
    await betterSupabase
      .connect(client, {}, { retry: false })
      .tags.list({ retry: true });
    await betterSupabase.connect(client).tags.list();
    expect(retried).toEqual([false, false, true]);
  });

  it("sends one call through its own fetch and the rest through the client's", async () => {
    const clientUrls: string[] = [];
    const callUrls: string[] = [];

    const client = new PostgrestClient("http://localhost/rest/v1", {
      fetch: async (input) => {
        clientUrls.push(String(input));

        return Response.json([]);
      },
    });

    const db = betterSupabase.connect(client);

    await db.tags.list({
      fetch: async (input) => {
        callUrls.push(String(input));

        return Response.json([]);
      },
    });
    await db.tags.list();

    expect(callUrls).toHaveLength(1);
    expect(clientUrls).toHaveLength(1);
    expect(callUrls[0]).toContain("/rest/v1/tags");
  });

  it("rejects a fetch that is not a function", async () => {
    const result = await betterSupabase
      .connect(new PostgrestClient("http://localhost/rest/v1"))
      // SAFETY: the test passes a bad value on purpose.
      .tags.list({ fetch: "nope" as never });

    expect(result.ok).toBe(false);
    expect(result.ok ? undefined : result.error.kind).toBe("invalid_request");
  });

  it("fails a call that runs past its timeout with a timeout error", async () => {
    const pending = (): object => {
      let settle: (value: unknown) => void = () => {};

      const self: object = Object.assign(
        new Promise((resolve) => {
          settle = resolve;
        }),
        {
          select: () => self,
          filter: () => self,
          order: () => self,
          limit: () => self,
          abortSignal: (signal: AbortSignal) => {
            signal.addEventListener("abort", () => {
              settle({
                data: null,
                error: { message: "AbortError: aborted", code: "20" },
              });
            });

            return self;
          },
        },
      );

      return self;
    };

    // SAFETY: the executor only calls from() and the builder methods above.
    const client = { from: pending } as unknown as PostgrestClientLike;
    const caller = new AbortController();

    const result = await betterSupabase
      .connect(client)
      .tags.list({ timeout: 5, signal: caller.signal });

    expect(result).toMatchObject({
      ok: false,
      error: { kind: "timeout", status: 504 },
    });
    expect(caller.signal.aborted).toBe(false);

    const executorLevel = await postgrestExecutor(client, {
      timeout: 5,
    }).execute({ ...(await captureSelect()) }, { errorMappers: [] });

    expect(executorLevel).toMatchObject({
      ok: false,
      error: { kind: "timeout", message: "The request timed out after 5 ms" },
    });
  });

  it("reports the caller's abort as aborted, not timeout", async () => {
    const { client } = capturingClient();
    const controller = new AbortController();
    controller.abort();

    const result = await betterSupabase
      .connect(client)
      .tags.list({ timeout: 1000, signal: controller.signal });

    expect(result).toMatchObject({ ok: false, error: { kind: "aborted" } });
  });

  it.each([0, -1, Number.NaN, "5"])(
    "rejects timeout %j before any request",
    async (timeout) => {
      const { client, requests } = capturingClient();

      const result = await betterSupabase
        .connect(client)
        .tags.list({ timeout: timeout as number });

      expect(result).toMatchObject({
        ok: false,
        error: { kind: "invalid_request" },
      });
      expect(requests).toHaveLength(0);
    },
  );
});

describe("postgrestExecutor retries and aborts", () => {
  const betterSupabase = createSupabase(schema);

  function recordingClient(retried: string[]): PostgrestClientLike {
    const builder = (kind: string): object => {
      const self: object = Object.assign(
        Promise.resolve({ data: [], error: null, count: 0 }),
        {
          select: () => self,
          insert: () => builder("insert"),
          update: () => builder("update"),
          delete: () => builder("delete"),
          filter: () => self,
          order: () => self,
          limit: () => self,
          abortSignal: () => self,
          retry: () => {
            retried.push(kind);

            return self;
          },
        },
      );

      return self;
    };

    return { from: () => builder("select") };
  }

  it("passes retry to reads and never to writes", async () => {
    const retried: string[] = [];
    const db = betterSupabase.connect(recordingClient(retried));

    await db.tags.list({ retry: true });
    await db.tags.update({ where: { name: "a" } }, { name: "b" }, {
      retry: true,
    } as never);
    await db.tags.delete({ where: { name: "a" } }, { retry: true } as never);

    expect(retried).toEqual(["select"]);
  });

  it("reports a caller's AbortSignal.timeout() as a timeout", async () => {
    const { client } = capturingClient();
    const db = betterSupabase.connect(client);

    const signal = AbortSignal.abort(
      new DOMException("signal timed out", "TimeoutError"),
    );

    const timedOut = await db.tags.list({ signal });
    const aborted = await db.tags.list({ signal: AbortSignal.abort() });

    expect(timedOut.ok ? undefined : timedOut.error.kind).toBe("timeout");
    expect(aborted.ok ? undefined : aborted.error.kind).toBe("aborted");
  });
});

describe("resolveUrlLengthLimit", () => {
  // SAFETY: only the urlLengthLimit fields are read.
  const client = (fields: object) => fields as unknown as PostgrestClientLike;

  it.each([
    [{}, {}, 6000],
    [{}, { urlLengthLimit: 9000 }, 9000],
    [{ urlLengthLimit: 8000 }, {}, 6000],
    [{ urlLengthLimit: 2000 }, {}, 2000],
    [{ rest: { urlLengthLimit: 1500 } }, {}, 1500],
    [{ rest: { urlLengthLimit: 1500 } }, { urlLengthLimit: 7000 }, 7000],
  ])("client %j with options %j allows %i", (fields, options, expected) => {
    expect(resolveUrlLengthLimit(client(fields), options)).toBe(expected);
  });

  it("reads db.urlLengthLimit from a supabase-js client", () => {
    const { client: supabase } = capturingClient();
    expect(resolveUrlLengthLimit(supabase, {})).toBe(6000);
  });

  it("chunks with urlLengthLimit", async () => {
    const { client, requests } = capturingClient();
    const ids = Array.from({ length: 40 }, (_, index) => `tag-${index}`);

    const result = await createSupabase(schema, { urlLengthLimit: 200 })
      .connect(client)
      .tags.list({ where: { id: { in: ids } } });

    expect(result.ok).toBe(true);
    expect(requests.length).toBeGreaterThan(1);
  });
});

async function captureSelect(): Promise<Operation> {
  const ops: Operation[] = [];

  const capture: Executor = {
    name: "capture",
    execute: (op) => {
      ops.push(op);

      return Promise.resolve(ok({ rows: [], count: null }));
    },
  };

  await createSupabase(schema).connect(capture).tags.list({ limit: 1 });
  const [op] = ops;

  if (!op) {
    throw new Error("no operation");
  }

  return op;
}

describe("postgrestExecutor pool pressure", () => {
  const betterSupabase = createSupabase(schema);

  const poolTimeout = () =>
    Response.json(
      {
        code: "PGRST003",
        message: "Timed out acquiring connection from connection pool.",
        details: null,
        hint: null,
      },
      { status: 504 },
    );

  function sequenced(answers: (() => Response)[]) {
    const methods: string[] = [];

    const client = new PostgrestClient("http://localhost/rest/v1", {
      fetch: async (_input, init) => {
        methods.push(init?.method ?? "GET");

        return (answers.shift() ?? (() => Response.json([])))();
      },
    });

    return { client, methods };
  }

  it("sends a read once more after PGRST003", async () => {
    const { client, methods } = sequenced([poolTimeout]);

    const db = betterSupabase.connect(
      client,
      {},
      { executor: postgrestExecutor(client, { readRetryDelayMs: 0 }) },
    );

    const listed = await db.tags.list();

    expect(listed.ok).toBe(true);
    expect(methods).toEqual(["GET", "GET"]);
  });

  it("retries a read only once, and never a write or a call with retry off", async () => {
    const { client, methods } = sequenced([
      poolTimeout,
      poolTimeout,
      poolTimeout,
      poolTimeout,
    ]);

    const db = betterSupabase.connect(
      client,
      {},
      { executor: postgrestExecutor(client, { readRetryDelayMs: 0 }) },
    );

    const listed = await db.tags.list();

    expect(listed.ok ? undefined : listed.error.kind).toBe("timeout");
    expect(methods).toEqual(["GET", "GET"]);

    const deleted = await db.tags.delete({ where: { name: "a" } });

    expect(deleted.ok).toBe(false);
    expect(methods).toEqual(["GET", "GET", "DELETE"]);

    await db.tags.list({ retry: false });
    expect(methods).toEqual(["GET", "GET", "DELETE", "GET"]);
  });

  it("retries a 503 only when the builder does not retry itself", async () => {
    let sent = 0;

    const builder = (): object => {
      sent += 1;

      const answer =
        sent === 1
          ? {
              data: null,
              error: { code: "", message: "Service Unavailable" },
              status: 503,
            }
          : { data: [], error: null, count: null, status: 200 };

      const self: object = Object.assign(Promise.resolve(answer), {
        select: () => self,
        filter: () => self,
        order: () => self,
        limit: () => self,
        abortSignal: () => self,
      });

      return self;
    };

    // SAFETY: the executor only calls from() and the builder methods above.
    const client = { from: builder } as unknown as PostgrestClientLike;

    const db = betterSupabase.connect(
      client,
      {},
      { executor: postgrestExecutor(client, { readRetryDelayMs: 0 }) },
    );

    expect((await db.tags.list()).ok).toBe(true);
    expect(sent).toBe(2);
  });

  it("keeps at most `concurrency` requests in flight", async () => {
    let active = 0;
    let peak = 0;

    const client = new PostgrestClient("http://localhost/rest/v1", {
      fetch: async () => {
        active += 1;
        peak = Math.max(peak, active);
        await new Promise((resolve) => {
          setTimeout(resolve, 5);
        });
        active -= 1;

        return Response.json([]);
      },
    });

    const db = betterSupabase.connect(
      client,
      {},
      { executor: postgrestExecutor(client, { concurrency: 2 }) },
    );

    const answers = await Promise.all(
      Array.from({ length: 6 }, async () => db.tags.list()),
    );

    expect(answers.every((answer) => answer.ok)).toBe(true);
    expect(peak).toBe(2);
  });
});

describe("postgrestExecutor select lists", () => {
  const betterSupabase = createSupabase(schema);

  it("sends the select list postgrest-js would, without cleaning it", async () => {
    const { client, requests } = capturingClient(() => ({ status: 200 }));
    const db = betterSupabase.connect(client);

    await db.tags.list({ select: ["id", "name"] });
    await db.customers.update(
      { where: { status: "lead" } },
      { status: "active" },
      { count: "planned" },
    );

    const list = requests[0]?.params.get("select") ?? "";

    expect(list).not.toBe("*");
    expect(list).not.toMatch(/\s/);

    const plain = new PostgrestClient("http://localhost/rest/v1")
      .from("tags")
      .select(list);

    // SAFETY: every postgrest-js builder has a `url` URL field.
    const plainUrl = (plain as unknown as { readonly url: URL }).url;

    expect(plainUrl.searchParams.get("select")).toBe(list);

    expect(requests[1]?.headers.get("prefer")).toContain("count=planned");
  });
});
