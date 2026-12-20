import { hashKey, QueryClient, skipToken } from "@tanstack/query-core";
import { describe, expect, it, vi } from "vitest";

import type { Executor } from "../../src/core/executor.ts";

import { createSupabase } from "../../src/core/define.ts";
import { DbException } from "../../src/core/errors.ts";
import { ok } from "../../src/core/result.ts";
import {
  createQueries,
  escapeLike,
  invalidateOnMutation,
  invalidateTables,
  optimistic,
} from "../../src/query/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const betterSupabase = createSupabase(schema);

function isInvalid(
  client: QueryClient,
  key: readonly unknown[],
): boolean | undefined {
  return client.getQueryCache().find({ queryKey: key, exact: true })?.state
    .isInvalidated;
}

describe("createQueries", () => {
  it("builds stable keys, table meta and runs through the repository", async () => {
    const { client, last } = capturingClient(() => ({
      body: [{ id: "c1", name: "Acme" }],
    }));

    const q = createQueries(betterSupabase, betterSupabase.connect(client));

    const options = q.customers.list({
      select: ["id", "name"],
      where: { status: "active" },
      include: { notes: { select: ["id"] } },
    });

    expect(options.queryKey).toEqual([
      "bsb",
      "customers",
      "list",
      {
        select: ["id", "name"],
        where: { status: "active" },
        include: { notes: { select: ["id"] } },
      },
    ]);
    expect(options.meta.bsTables).toEqual(["customers", "notes"]);
    expect(q.customers.key).toEqual(["bsb", "customers"]);
    expect(q.$key).toEqual(["bsb"]);

    const queryClient = new QueryClient();

    expect(await queryClient.query(options)).toEqual([
      { id: "c1", name: "Acme" },
    ]);
    expect(last().params.get("status")).toBe("eq.active");
  });

  it("keeps scoped keys apart and still invalidates them by table", async () => {
    const db = betterSupabase.connect(capturingClient().client);
    const remote = createQueries(betterSupabase, db);
    const local = createQueries(betterSupabase, db, { scope: "local" });
    const remoteKey = remote.customers.list({}).queryKey;
    const localKey = local.customers.list({}).queryKey;

    expect(localKey).toEqual([...remoteKey, { scope: "local" }]);
    expect(local.$rpc("lookup" as never, {} as never).queryKey.at(-1)).toEqual({
      scope: "local",
    });
    expect(hashKey(localKey)).not.toBe(hashKey(remoteKey));

    const client = new QueryClient();
    client.setQueryData(localKey, []);
    client.setQueryData(remoteKey, []);
    await invalidateTables(client, ["customers"]);

    expect(isInvalid(client, localKey)).toBe(true);
    expect(isInvalid(client, remoteKey)).toBe(true);
  });

  it("rejects with DbException", async () => {
    const { client } = capturingClient(() => ({
      status: 403,
      body: { code: "42501", message: "denied" },
    }));

    const q = createQueries(betterSupabase, betterSupabase.connect(client));

    await expect(
      new QueryClient().query(q.customers.count()),
    ).rejects.toBeInstanceOf(DbException);
  });

  it("passes skipToken through as the queryFn", () => {
    const q = createQueries(
      betterSupabase,
      betterSupabase.connect(capturingClient().client),
    );

    expect(q.customers.get(skipToken).queryFn).toBe(skipToken);
    expect(q.customers.list(skipToken).queryKey).toEqual([
      "bsb",
      "customers",
      "list",
      "$skip",
    ]);
  });

  it("hashes equal queries alike whatever their key order", () => {
    const { client } = capturingClient(() => ({ body: [] }));
    const q = createQueries(betterSupabase, betterSupabase.connect(client));

    const first = q.customers.list({
      where: { status: "active", name: { ilike: "a%" } },
      select: ["id"],
    });

    const second = q.customers.list({
      select: ["id"],
      where: { name: { ilike: "a%" }, status: "active" },
    });

    expect(hashKey(first.queryKey)).toBe(hashKey(second.queryKey));
  });

  it("hashes keys whose arguments hold bigint values", async () => {
    const { client, last } = capturingClient(() => ({ body: [] }));
    const q = createQueries(betterSupabase, betterSupabase.connect(client));
    const where = { id: { in: [9_007_199_254_740_993n] } };

    const options = [
      q.notes.list({ where } as never),
      q.notes.infinite({ where, size: 5 } as never),
      q.notes.infinitePages({ where, size: 5 } as never),
      q.$rpc("lookup" as never, { id: 9_007_199_254_740_993n } as never),
    ];

    for (const option of options) {
      expect(() => hashKey(option.queryKey)).not.toThrow();
    }

    expect(options[0]?.queryKey).toEqual([
      "bsb",
      "notes",
      "list",
      { where: { id: { in: [{ $bigint: "9007199254740993" }] } } },
    ]);
    expect(hashKey(options[0]!.queryKey)).not.toBe(
      hashKey(
        q.notes.list({ where: { id: { in: ["9007199254740992"] } } }).queryKey,
      ),
    );

    await new QueryClient().query(options[0] as never);

    expect(last().params.get("id")).toBe("in.(9007199254740993)");
  });

  it("applies the configured staleTime", () => {
    const q = createQueries(
      betterSupabase,
      betterSupabase.connect(capturingClient().client),
      { staleTime: 30_000 },
    );

    expect(q.customers.count().staleTime).toBe(30_000);
    expect(q.customers.infinite({ size: 5 }).staleTime).toBe(30_000);
  });

  it("pages cursors for useInfiniteQuery", async () => {
    const { client, requests } = capturingClient(() => ({
      body: [
        { id: "a", name: "A" },
        { id: "b", name: "B" },
      ],
    }));

    const q = createQueries(betterSupabase, betterSupabase.connect(client));

    const options = q.customers.infinite({
      select: ["id", "name"],
      size: 1,
      orderBy: { name: "asc" },
    });

    const data = await new QueryClient().infiniteQuery(options);

    expect(data.pages[0]).toMatchObject({
      items: [{ id: "a", name: "A" }],
      hasMore: true,
    });
    expect(options.getNextPageParam(data.pages[0]!)).toEqual(
      expect.any(String),
    );
    expect(requests[0]!.params.get("limit")).toBe("2");
  });

  it("pages numbers for useInfiniteQuery", async () => {
    const { client, requests } = capturingClient(() => ({
      body: [{ id: "a" }, { id: "b" }, { id: "c" }],
    }));

    const q = createQueries(betterSupabase, betterSupabase.connect(client));

    const options = q.customers.infinitePages({
      select: ["id"],
      size: 2,
      page: 2,
    });

    expect(options.initialPageParam).toBe(2);

    const data = await new QueryClient().infiniteQuery(options);

    expect(requests[0]!.params.get("offset")).toBe("2");
    expect(options.getNextPageParam(data.pages[0]!)).toBe(3);
  });

  it("turns specs into query options and prefetches them", async () => {
    const { client } = capturingClient(() => ({ body: [{ id: "c1" }] }));
    const q = createQueries(betterSupabase, betterSupabase.connect(client));
    const spec = betterSupabase.spec.customers.list({ select: ["id"] });
    const shipped = JSON.parse(JSON.stringify(spec)) as typeof spec;

    expect(q.$spec(shipped).queryKey).toEqual(
      q.customers.list({ select: ["id"] }).queryKey,
    );

    const queryClient = new QueryClient();
    await q.$prefetch(queryClient, shipped);

    expect(queryClient.getQueryData(q.$spec(shipped).queryKey)).toEqual([
      { id: "c1" },
    ]);
  });

  it("invalidates every query that read a changed table", async () => {
    const { client } = capturingClient(() => ({
      body: [{ id: "c1", name: "New" }],
    }));

    const db = betterSupabase.connect(client);
    const q = createQueries(betterSupabase, () => db);
    const queryClient = new QueryClient();
    const withNotes = q.notes.list({ include: { customer: true } });
    const organizations = q.organizations.list();
    queryClient
      .getQueryCache()
      .build(queryClient, {
        queryKey: withNotes.queryKey,
        meta: withNotes.meta,
      })
      .setData([]);
    queryClient.setQueryData(organizations.queryKey, []);
    queryClient.setQueryData(["bsb", "customers", "custom"], 1);

    const options = q.customers.update({ select: ["id", "name"] });
    const data = await options.mutationFn({ id: "c1", patch: { name: "New" } });
    await options.onSuccess(
      data,
      { id: "c1", patch: { name: "New" } },
      undefined,
      { client: queryClient },
    );

    expect(isInvalid(queryClient, withNotes.queryKey)).toBe(true);
    expect(isInvalid(queryClient, ["bsb", "customers", "custom"])).toBe(true);
    expect(isInvalid(queryClient, organizations.queryKey)).toBe(false);

    const stop = invalidateOnMutation(betterSupabase, queryClient);
    queryClient.setQueryData(["bsb", "customerTags", "x"], 1);
    await db.tags.delete("t1").orThrow();
    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });

    expect(isInvalid(queryClient, ["bsb", "customerTags", "x"])).toBe(true);

    stop();
  });

  it("ignores an empty table list", async () => {
    const queryClient = new QueryClient();
    queryClient.setQueryData(["bsb", "customers"], 1);
    await invalidateTables(queryClient, []);

    expect(isInvalid(queryClient, ["bsb", "customers"])).toBe(false);
  });

  it("builds rpc query and mutation options", async () => {
    const calls: string[] = [];

    const executor: Executor = {
      name: "rpc",
      execute: () => Promise.resolve(ok({ rows: [], count: null })),
      rpc: (name) => {
        calls.push(name);

        return Promise.resolve(ok(42));
      },
    };

    const withRpc = betterSupabase.defineRpc("archive_customer" as never, {
      invalidates: ["customers"],
    });

    const q = createQueries(withRpc, withRpc.connect(executor));

    const rpc = q.$rpc("customer_stats" as never, undefined, {
      tables: ["customers"],
    });

    expect(rpc.queryKey).toEqual(["bsb", "$rpc", "customer_stats", {}]);
    expect(rpc.meta.bsTables).toEqual(["customers"]);

    const queryClient = new QueryClient();

    expect(await queryClient.query(rpc)).toBe(42);

    const mutation = q.$rpcMutation("archive_customer" as never);
    await mutation.mutationFn({} as never);
    await mutation.onSuccess(42 as never, {} as never, undefined, {
      client: queryClient,
    });

    expect(isInvalid(queryClient, rpc.queryKey)).toBe(true);
    expect(calls).toEqual(["customer_stats", "archive_customer"]);
  });
});

describe("query helpers", () => {
  it("keeps a numbered window with maxPages and loads backwards", () => {
    const q = createQueries(
      betterSupabase,
      betterSupabase.connect(capturingClient().client),
    );

    const pages = q.customers.infinitePages({ size: 2 }, { maxPages: 3 });

    expect(pages.maxPages).toBe(3);

    const page = (number: number) => ({
      items: [],
      page: { number, size: 2, total: null, pages: null, hasMore: true },
    });

    expect(pages.getPreviousPageParam?.(page(1))).toBeUndefined();
    expect(pages.getPreviousPageParam?.(page(4))).toBe(3);
    expect(q.customers.infinite({ size: 2 }, { maxPages: 2 }).maxPages).toBe(2);
    expect("maxPages" in q.customers.infinite({ size: 2 })).toBe(false);
  });

  it("seeds findById from the full row a write returns", async () => {
    const { client } = capturingClient(() => ({
      body: [{ id: "c1", name: "Acme" }],
    }));

    const q = createQueries(betterSupabase, betterSupabase.connect(client));
    const queryClient = new QueryClient();
    const create = q.customers.create();
    const input = { organizationId: "o1", name: "Acme" };
    const row = await create.mutationFn(input);
    await create.onSuccess(row, input, undefined, { client: queryClient });

    expect(queryClient.getQueryData(q.customers.get("c1").queryKey)).toEqual({
      id: "c1",
      name: "Acme",
    });

    const narrow = q.customers.update({ select: ["id"] });
    await narrow.onSuccess({ id: "c2" }, { id: "c2", patch: {} }, undefined, {
      client: queryClient,
    });

    expect(
      queryClient.getQueryData(q.customers.get("c2").queryKey),
    ).toBeUndefined();
  });

  it("indexes queries by table and skips the scan when none read it", async () => {
    const queryClient = new QueryClient();
    const cache = queryClient.getQueryCache();
    queryClient.setQueryData(["bsb", "customers", "a"], 1);
    await invalidateTables(queryClient, ["customers"]);

    expect(isInvalid(queryClient, ["bsb", "customers", "a"])).toBe(true);

    queryClient.setQueryData(["bsb", "notes", "b"], 1);
    await invalidateTables(queryClient, ["notes"]);

    expect(isInvalid(queryClient, ["bsb", "notes", "b"])).toBe(true);

    queryClient.removeQueries({ queryKey: ["bsb", "notes"] });
    const findAll = vi.spyOn(cache, "findAll");
    await invalidateTables(queryClient, ["notes", "organizations"]);

    expect(findAll).not.toHaveBeenCalled();
  });

  it("rewrites, rolls back and refetches cached lists optimistically", async () => {
    const queryClient = new QueryClient();
    const context = { client: queryClient };

    type Row = { id: string; name: string };

    const list = { queryKey: ["bsb", "customers", "list", {}] as never };
    queryClient.setQueryData<Row[]>(list.queryKey, [
      { id: "a", name: "A" },
      { id: "b", name: "B" },
    ]);
    const data = () => queryClient.getQueryData<Row[]>(list.queryKey);

    const create = optimistic.create<Row, { name: string }>(
      list,
      (input) => ({ id: "tmp", ...input }),
      { position: "start" },
    );

    const created = await create.onMutate({ name: "C" }, context);

    expect(data()?.map((row) => row.id)).toEqual(["tmp", "a", "b"]);

    create.onError(new Error("x"), { name: "C" }, created, context);

    expect(data()?.map((row) => row.id)).toEqual(["a", "b"]);

    const update = optimistic.update<Row>(list);
    await update.onMutate({ id: "a", patch: { name: "Z" } }, context);

    expect(data()?.[0]).toEqual({ id: "a", name: "Z" });

    const remove = optimistic.remove<Row>(list);
    await remove.onMutate("b", context);

    expect(data()?.map((row) => row.id)).toEqual(["a"]);

    await remove.onSettled(undefined, null, "b", undefined, context);

    expect(isInvalid(queryClient, list.queryKey)).toBe(true);

    const empty = { queryKey: ["bsb", "notes", "list"] as never };

    const rewrite = optimistic<Row[], string>([empty], (rows) => rows);
    const snapshot = await rewrite.onMutate("x", context);

    expect(queryClient.getQueryData<Row[]>(empty.queryKey)).toBeUndefined();

    rewrite.onError(new Error("failed"), "x", snapshot, context);

    expect(queryClient.getQueryData<Row[]>(empty.queryKey)).toBeUndefined();
  });

  it("re-exports escapeLike", () => {
    expect(escapeLike("50%_off\\")).toBe("50\\%\\_off\\\\");
  });
});
