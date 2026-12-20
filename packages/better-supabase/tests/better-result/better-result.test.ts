import { Result, TaggedError } from "better-result";
import { describe, expect, it, vi } from "vitest";

import type { DbError } from "../../src/core/errors.ts";

import { withBetterResult } from "../../src/better-result/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import {
  AsyncResult,
  defineBetterResultErrors,
} from "../../src/core/result.ts";
import { defineListQuery } from "../../src/list/index.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

class NotFound extends TaggedError("NotFound")<{
  message: string;
  error: DbError;
}> {}

class DbFailure extends TaggedError("DbFailure")<{
  message: string;
  error: DbError;
}> {}

const toResult = defineBetterResultErrors(
  Result,
  { not_found: NotFound },
  DbFailure,
);

const betterSupabase = createSupabase(schema);
const customer = { id: "c1", name: "Acme" };

describe("withBetterResult", () => {
  it("returns better-result values from repository reads and writes", async () => {
    const { client, requests } = capturingClient((request) =>
      request.method === "GET"
        ? { body: [customer] }
        : { status: 201, body: [customer] },
    );

    const db = withBetterResult(betterSupabase.connect(client), toResult);

    const found = await db.customers.list({ select: ["id", "name"] });

    expect(found.isOk() && found.value).toEqual([customer]);

    const created = await db.customers.create({
      name: "Acme",
      organizationId: "o1",
    });

    expect(created.isOk()).toBe(true);
    expect(requests.map((request) => request.method)).toEqual(["GET", "POST"]);
  });

  it("maps errors through the converter", async () => {
    const { client } = capturingClient(() => ({ body: [] }));
    const db = withBetterResult(betterSupabase.connect(client), toResult);

    const missing = await db.customers.get("c1");

    expect(missing.isErr() && missing.error).toBeInstanceOf(NotFound);

    const { client: failing } = capturingClient(() => ({
      status: 409,
      body: { code: "23505", message: "duplicate key value" },
    }));

    const conflict = await withBetterResult(
      betterSupabase.connect(failing),
      toResult,
    ).customers.create({ name: "Acme", organizationId: "o1" });

    expect(conflict.isErr() && conflict.error).toBeInstanceOf(DbFailure);
  });

  it("accepts a Result namespace with mapError", async () => {
    const { client } = capturingClient(() => ({ body: [] }));

    const db = withBetterResult(betterSupabase.connect(client), {
      Result,
      mapError: (error: DbError) => error.kind,
    });

    const missing = await db.customers.get("c1");

    expect(missing.isErr() && missing.error).toBe("not_found");
  });

  it("converts $rpc, $table, $list and $from, and keeps db unchanged", async () => {
    const { client } = capturingClient((request) =>
      request.path.includes("/rpc/")
        ? { body: [{ id: "o1", name: "Acme" }] }
        : { body: [customer] },
    );

    const plain = betterSupabase.connect(client);
    const db = withBetterResult(plain, toResult);

    const organizations = await db.$rpc("my_organizations");

    expect(organizations.isOk() && organizations.value).toEqual([
      { id: "o1", name: "Acme" },
    ]);

    const counted = await db.$table("customers").list({ limit: 1 });

    expect(counted.isOk() && counted.value).toEqual([customer]);

    const list = defineListQuery(betterSupabase, "customers", {
      sorts: { name: { name: "asc" } },
      defaultSort: "name",
      pageSize: 10,
    });

    const page = await db.$list(list, list.defaults);

    expect(page.isOk() && page.value.items).toEqual([customer]);

    const converted = await db.$from(
      AsyncResult.err(dbError("forbidden", "No")),
    );

    expect(converted.isErr() && converted.error).toBeInstanceOf(DbFailure);

    expect(db.$db).toBe(plain);
    expect(plain.customers.list()).toBeInstanceOf(AsyncResult);
    expect(db.customers).toBe(db.customers);
    expect(Object.keys(db)).toContain("customers");
    expect("customers" in db).toBe(true);
    expect("nope" in db).toBe(false);
    expect({ ...db }.customers).toBe(db.customers);
  });

  it("wraps each repository once and passes plain values through", () => {
    const { client } = capturingClient();
    const db = withBetterResult(betterSupabase.connect(client), toResult);

    expect(db.$table("customers")).toBe(db.customers);
    expect(db.customers.$tableName).toBe("customers");
    expect(() => db.$table("nope" as "customers")).toThrow(TypeError);
  });

  it("sees new tables registered after the first lookup without enumerating the db", async () => {
    const { client } = capturingClient(() => ({ body: [customer] }));
    const { customers, ...tables } = schema.meta.tables;

    if (!customers) {
      throw new Error("Missing fixture table");
    }

    const lazy = createSupabase(
      defineSchema({ ...schema.meta, tables, lazyTables: true }),
    );

    const ownKeys = vi.fn(Reflect.ownKeys);
    const connected = lazy.connect(client);
    const plain = new Proxy<typeof connected>(connected, { ownKeys });
    const view = withBetterResult(plain, toResult);

    expect("customers" in view).toBe(false);
    expect("tags" in view).toBe(true);

    lazy.registerTable(customers);

    expect("customers" in view).toBe(true);
    expect(view.$table("customers")).toBe(view["customers"]);
    expect(ownKeys).not.toHaveBeenCalled();
    expect(Object.keys(view)).toContain("customers");
    expect(ownKeys).toHaveBeenCalledOnce();

    const found = await view.$table("customers").list();

    expect(found.isOk() && found.value).toEqual([customer]);
  });

  it("leaves non-enumerable block clients and unrelated helpers untouched", async () => {
    const { client } = capturingClient(() => ({ body: [customer] }));
    const plain = betterSupabase.connect(client);

    const unrelated = vi.fn(() => {
      throw new Error("Unexpected client or helper");
    });

    Object.defineProperty(plain, "notifications", { get: unrelated });
    Object.defineProperty(plain, "$search", { get: unrelated });

    const view = withBetterResult(plain, toResult);

    expect("notifications" in view).toBe(false);
    expect(
      Object.getOwnPropertyDescriptor(view, "notifications"),
    ).toBeUndefined();
    expect(view.toString()).toBe("[object Object]");
    expect((await view.customers.list()).isOk()).toBe(true);
    expect(unrelated).not.toHaveBeenCalled();
  });

  it("converts settled Results, PromiseLike<Result> and rejects invalid $from values", async () => {
    const { client } = capturingClient();
    const db = withBetterResult(betterSupabase.connect(client), toResult);

    const okSettled = await db.$from({ ok: true, data: "hello", error: null });

    expect(okSettled.isOk() && okSettled.value).toBe("hello");

    const errSettled = await db.$from({
      ok: false,
      data: null,
      error: dbError("not_found", "Missing"),
    });

    expect(errSettled.isErr() && errSettled.error).toBeInstanceOf(NotFound);

    const okPromise = await db.$from(
      Promise.resolve({ ok: true, data: 42, error: null }),
    );

    expect(okPromise.isOk() && okPromise.value).toBe(42);

    const errPromise = await db.$from(
      Promise.resolve({
        ok: false,
        data: null,
        error: dbError("forbidden", "Denied"),
      }),
    );

    expect(errPromise.isErr() && errPromise.error).toBeInstanceOf(DbFailure);

    await expect(
      db.$from(
        Promise.resolve({ ok: "not-a-bool" } as unknown as {
          ok: true;
          data: string;
          error: null;
        }),
      ),
    ).rejects.toThrow(TypeError);

    expect(() => db.$from(null as unknown as AsyncResult<unknown>)).toThrow(
      TypeError,
    );
    expect(() =>
      db.$from({ ok: true } as unknown as AsyncResult<unknown>),
    ).toThrow(TypeError);
    expect(() =>
      db.$from({ ok: false } as unknown as AsyncResult<unknown>),
    ).toThrow(TypeError);
  });

  it("wraps plugin methods returning thenables, AsyncResult-likes, and plain values", async () => {
    const fakeRepo = {
      $tableName: "custom",
      plain: () => "sync-value",
      thenableResult: () =>
        Promise.resolve({ ok: true, data: "from-promise", error: null }),
      thenablePlain: () => Promise.resolve("plain-promise"),
      asyncLike: () =>
        Object.assign(
          Promise.resolve({ ok: true, data: "async-like", error: null }),
          {
            orThrow: () => Promise.resolve("async-like"),
            map: () => undefined,
          },
        ),
    };

    const fakeDb = {
      custom: fakeRepo,
      $table: (name: string) => (name === "custom" ? fakeRepo : undefined),
      $rpc: () => AsyncResult.ok("rpc"),
      $run: () => AsyncResult.ok("run"),
      $many: () => AsyncResult.ok("many"),
      $search: () => AsyncResult.ok("search"),
    };

    const db = withBetterResult(
      fakeDb as unknown as ReturnType<typeof betterSupabase.connect>,
      toResult,
    ) as unknown as {
      custom: {
        plain: () => string;
        thenableResult: () => Promise<Result<string, DbFailure>>;
        thenablePlain: () => Promise<string>;
        asyncLike: () => Promise<Result<string, DbFailure>>;
      };
    };

    expect(db.custom.plain()).toBe("sync-value");
    expect(await db.custom.thenablePlain()).toBe("plain-promise");

    const fromPromise = await db.custom.thenableResult();

    expect(fromPromise.isOk() && fromPromise.value).toBe("from-promise");

    const fromLike = await db.custom.asyncLike();

    expect(fromLike.isOk() && fromLike.value).toBe("async-like");
  });
});
