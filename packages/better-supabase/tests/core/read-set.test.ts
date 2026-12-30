import { describe, expect, expectTypeOf, it, vi } from "vitest";

import type { ExecuteResult, Executor } from "../../src/core/executor.ts";
import type { Result } from "../../src/core/result.ts";
import type { Operation } from "../../src/ir/types.ts";

import { defineBlock, defineBlocks } from "../../src/blocks/index.ts";
import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { batchingExecutor } from "../../src/core/batch.ts";
import { blockRead } from "../../src/core/block-reads.ts";
import { createSupabase } from "../../src/core/define.ts";
import { definePlugin } from "../../src/core/plugin.ts";
import { defineReadSet, readSetTables } from "../../src/core/read-set.ts";
import { ok } from "../../src/core/result.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { compileReadSet, compileReadSets } from "../../src/sql/read-sets.ts";
import { capturingClient } from "../fixtures/client.ts";
import contract from "../fixtures/generated-camel.contract.js";
import { schema } from "../fixtures/generated-camel.ts";

const { schema: meta } = contract;

const betterSupabase = createSupabase(schema);
const USER = "00000000-0000-0000-0000-000000000001";

const chrome = defineReadSet(
  betterSupabase,
  "app_chrome",
  { params: { organizationId: "uuid", kinds: "text[]", search: "text" } },
  (s, p) => ({
    customers: s.customers.list({
      select: ["id", "name"],
      where: { organizationId: p.organizationId, name: { contains: p.search } },
      orderBy: { name: "asc" },
      limit: 5,
    }),
    calls: s.notes.count({
      where: {
        organizationId: p.organizationId,
        kind: { in: p.kinds as readonly ("call" | "email")[] },
      },
    }),
    first: s.customers.list({
      select: ["id"],
      where: { organizationId: p.organizationId, status: "active" },
      limit: 1,
    }),
  }),
);

const mine = defineReadSet(betterSupabase, "mine", {}, (s, _p, auth) => ({
  mine: s.customers.count({ where: { createdBy: auth.uid } }),
  named: s.customers.count({ where: { name: { contains: auth.uid } } }),
}));

function fakeExecutor(): Executor & {
  batches: Operation[][];
  executed: Operation[];
} {
  const batches: Operation[][] = [];
  const executed: Operation[] = [];

  const answer = (op: Operation): Result<ExecuteResult> =>
    ok({
      rows: op.kind === "select" && op.head ? [] : [{ id: op.table.key }],
      count: 3,
    });

  return {
    name: "fake",
    batches,
    executed,
    execute: async (op) => {
      executed.push(op);

      return answer(op);
    },
    batch: async (ops) => {
      batches.push([...ops]);

      return ops.map(answer);
    },
  };
}

describe("defineReadSet", () => {
  it("rejects names that are not snake_case", () => {
    expect(() =>
      defineReadSet(betterSupabase, "App-Chrome", {}, (s) => ({
        all: s.tags.count(),
      })),
    ).toThrow(/snake_case/);
  });

  it("rejects parameter types that are not plain type names", () => {
    expect(() =>
      defineReadSet(
        betterSupabase,
        "typed",
        { params: { id: "uuid); drop table x; --" as "uuid" } },
        (s) => ({ all: s.tags.count() }),
      ),
    ).toThrow(/invalid type/);
  });

  it("rejects entries that are not specs", () => {
    expect(() =>
      defineReadSet(betterSupabase, "broken", {}, () => ({
        nope: {} as never,
      })),
    ).toThrow(/not a spec/);
  });

  it("warns when runtime plugins scope tables the generated function reads", () => {
    const warn = vi.fn();
    const logger = { debug() {}, info() {}, warn, error() {} };

    const scoped = createSupabase(schema, { logger }).use(
      membershipsExtension(),
    );

    defineReadSet(scoped, "scoped", {}, (s) => ({
      customers: s.customers.count(),
    }));

    expect(warn).toHaveBeenCalledOnce();
    expect(warn.mock.calls[0]?.[0]).toContain(
      'read set "scoped" reads customers, which tenant scope at runtime',
    );

    defineReadSet(createSupabase(schema, { logger }), "plain", {}, (s) => ({
      customers: s.customers.count(),
    }));

    expect(warn).toHaveBeenCalledOnce();
  });

  it("names plugins by the flags they declare in scopes", () => {
    const warn = vi.fn();
    const logger = { debug() {}, info() {}, warn, error() {} };
    const transformQuery = (op: Operation): Operation => op;

    const inspector = definePlugin({
      name: "inspector",
      scopes: [],
      transformQuery,
    });

    const versioned = definePlugin({
      name: "versioned",
      scopes: ["version"],
      transformQuery,
    });

    const opaque = definePlugin({ name: "opaque", transformQuery });
    const base = createSupabase(schema, { logger });
    defineReadSet(base.use(inspector).use(versioned), "quiet", {}, (s) => ({
      tags: s.tags.count(),
    }));

    expect(warn).not.toHaveBeenCalled();

    defineReadSet(base.use(inspector).use(opaque), "loud", {}, (s) => ({
      tags: s.tags.count(),
    }));

    expect(warn.mock.calls[0]?.[0]).toContain(
      'read set "loud" reads tags, which opaque scope at runtime',
    );
  });

  it("lists every table the set reads", () => {
    expect(readSetTables(chrome).toSorted()).toEqual(["customers", "notes"]);
  });
});

describe("compileReadSet", () => {
  it("writes a stable, security invoker function that reads p", async () => {
    const { sql } = await compileReadSet(chrome);

    expect(sql).toContain(
      "create or replace function public.rs_app_chrome(p jsonb)",
    );
    expect(sql).toContain(
      "language sql stable security invoker set search_path = ''",
    );
    expect(sql).toContain("((p->>'organizationId')::uuid)");
    expect(sql).toContain(
      "(array(select jsonb_array_elements_text(p->'kinds'))::text[])",
    );
    expect(sql).toContain("('%' || (p->>'search') || '%')");
    expect(sql).toContain("'active'");
    expect(sql).not.toMatch(/\$\d/);
    expect(sql).toContain(
      "grant execute on function public.rs_app_chrome(jsonb) to authenticated;",
    );
    expect(sql).not.toContain("to anon");
  });

  it("grants the roles the set lists", async () => {
    const open = defineReadSet(
      betterSupabase,
      "open",
      { roles: ["anon"] },
      (s) => ({ tags: s.tags.count() }),
    );

    expect((await compileReadSet(open)).sql).toContain(
      "grant execute on function public.rs_open(jsonb) to anon;",
    );
  });

  it("refuses a placeholder used as the wrong shape", async () => {
    const wrong = defineReadSet(
      betterSupabase,
      "wrong",
      { params: { id: "uuid" } },
      (s, p) => ({ one: s.customers.count({ where: { id: { in: [p.id] } } }) }),
    );

    await expect(compileReadSet(wrong)).rejects.toThrow(/used as/);
  });

  it("inlines booleans, numbers, instants and escaped lists", async () => {
    const at = Temporal.Instant.from("2026-01-02T03:04:05Z");

    const set = defineReadSet(betterSupabase, "literals", {}, (s) => ({
      primary: s.locations.count({
        where: { isPrimary: true, city: { notIn: ['a"b', "c\\d"] } },
      }),
      secondary: s.locations.count({ where: { isPrimary: false } }),
      recent: s.customers.count({
        where: {
          createdAt: { gte: at as never },
          kvk: { in: [null, at] as never },
          name: { in: [12 as never, 10n as never] },
        },
      }),
    }));

    const { sql } = await compileReadSet(set);

    expect(sql).toContain("true");
    expect(sql).toContain("false");
    expect(sql).toContain("'2026-01-02T03:04:05Z'");
    expect(sql).toContain(String.raw`{"a\"b","c\\d"}`);
    expect(sql).toContain('{"2026-01-02T03:04:05Z"}');
    expect(sql).toMatch(/"kvk" is null/);
    expect(sql).toContain('{"12","10"}');
    expect(sql).not.toMatch(/\$\d/);
  });

  it("writes an empty entry for a filter that matches nothing", async () => {
    const set = defineReadSet(betterSupabase, "nothing", {}, (s) => ({
      none: s.customers.list({ where: { id: { in: [] } } }),
    }));

    expect((await compileReadSet(set)).sql).toContain(
      "jsonb_build_object('rows', '[]'::jsonb, 'count', 0)",
    );
  });

  it("refuses values it cannot inline", async () => {
    const infinite = defineReadSet(betterSupabase, "infinite", {}, (s) => ({
      one: s.customers.count({ where: { name: Infinity as never } }),
    }));

    await expect(compileReadSet(infinite)).rejects.toThrow(/Cannot inline/);

    const nested = defineReadSet(
      betterSupabase,
      "nested",
      { params: { id: "uuid" } },
      (s, p) => ({
        one: s.customers.count({ where: { id: { in: [p.id, "x"] } } }),
      }),
    );

    await expect(compileReadSet(nested)).rejects.toThrow(
      /inside a literal list/,
    );
  });

  it("refuses a placeholder for an unknown parameter", async () => {
    const set = defineReadSet(
      betterSupabase,
      "unknown_param",
      { params: { id: "uuid" } },
      (s, p) => ({ one: s.customers.count({ where: { id: p.id } }) }),
    );

    await expect(compileReadSet({ ...set, params: {} })).rejects.toThrow(
      /no parameter "id"/,
    );
  });

  it("refuses an entry for an unknown table", async () => {
    const set = defineReadSet(betterSupabase, "unknown_table", {}, (s) => ({
      one: s.tags.count(),
    }));

    const broken = {
      ...set,
      specs: { one: { ...set.specs.one, table: "nope" } },
    };

    await expect(compileReadSet(broken)).rejects.toThrow(
      /unknown table "nope"/,
    );
  });

  it("refuses a body that holds the dollar-quote tag", async () => {
    const set = defineReadSet(betterSupabase, "tagged", {}, (s) => ({
      one: s.customers.count({ where: { name: "$rs$" } }),
    }));

    await expect(compileReadSet(set)).rejects.toThrow(/contains "\$rs\$"/);
  });
});

describe("auth.uid", () => {
  it("compiles to auth.uid() in the function, also inside a string", async () => {
    const { sql } = await compileReadSet(mine);

    expect(sql).toContain('t0."created_by" = (select auth.uid())');
    expect(sql).toContain("((select auth.uid())::text)");
    expect(sql).not.toContain("p->>");
  });

  it("refuses auth.uid inside a list", async () => {
    const listed = defineReadSet(
      betterSupabase,
      "listed",
      {},
      (s, _p, auth) => ({
        mine: s.customers.count({ where: { createdBy: { in: [auth.uid] } } }),
      }),
    );

    await expect(compileReadSet(listed)).rejects.toThrow(
      /auth\.uid is a single value/,
    );
  });

  it("sends no user id over PostgREST", async () => {
    const { client, requests } = capturingClient(() => ({
      body: { mine: { rows: [], count: 2 }, named: { rows: [], count: 0 } },
    }));

    const result = await betterSupabase.connect(client).$many(mine, {});

    expect(result.ok && result.data).toEqual({ mine: 2, named: 0 });
    expect(JSON.parse(requests[0]!.params.get("p")!)).toEqual({});
  });

  it("binds the verified sub claim on a batch executor", async () => {
    const executor = fakeExecutor();

    const result = await betterSupabase
      .connect(executor, { claims: { sub: USER } })
      .$many(mine, {});

    expect(result.ok).toBe(true);

    const text = JSON.stringify(executor.batches[0]);

    expect(text).toContain(USER);
    expect(text).not.toContain("\\u0000");
  });

  it("fails on a batch executor without user claims", async () => {
    const executor = fakeExecutor();
    const result = await betterSupabase.connect(executor).$many(mine, {});

    expect(!result.ok && result.error.kind).toBe("invalid_request");
    expect(!result.ok && result.error.message).toMatch(/reads auth\.uid/);
    expect(executor.batches).toHaveLength(0);
  });
});

describe("compileReadSets", () => {
  const a = defineReadSet(betterSupabase, "b_set", {}, (s) => ({
    one: s.tags.count(),
  }));

  const b = defineReadSet(betterSupabase, "a_set", {}, (s) => ({
    one: s.tags.count(),
  }));

  it("compiles each set once, sorted by name", async () => {
    const compiled = await compileReadSets([a, b, a]);

    expect(compiled.map((set) => set.name)).toEqual(["a_set", "b_set"]);
  });

  it("throws on two sets with the same name", async () => {
    const twin = defineReadSet(betterSupabase, "b_set", {}, (s) => ({
      one: s.notes.count(),
    }));

    await expect(compileReadSets([a, twin])).rejects.toThrow(
      /Two read sets are named "b_set"/,
    );
  });
});

describe("db.$many over PostgREST", () => {
  it("runs a read set as one GET and decodes each entry", async () => {
    const { client, requests } = capturingClient(() => ({
      body: {
        customers: { rows: [{ id: "c1", name: "Acme" }], count: null },
        calls: { rows: [], count: 4 },
        first: { rows: [], count: null },
      },
    }));

    const db = betterSupabase.connect(client);

    const result = await db.$many(chrome, {
      organizationId: USER,
      kinds: ["call"],
      search: "ac",
    });

    expect(result.ok && result.data).toEqual({
      customers: [{ id: "c1", name: "Acme" }],
      calls: 4,
      first: [],
    });
    expect(requests).toHaveLength(1);
    expect(requests[0]!.method).toBe("GET");
    expect(requests[0]!.path).toBe("/rest/v1/rpc/rs_app_chrome");
    expect(JSON.parse(requests[0]!.params.get("p")!)).toEqual({
      organizationId: USER,
      kinds: ["call"],
      search: "ac",
    });
    expect(db.$stats().calls).toBe(1);
  });

  it("fails without calling the database when a parameter is missing", async () => {
    const { client, requests } = capturingClient();

    const result = await betterSupabase
      .connect(client)
      .$many(chrome, { organizationId: USER } as never);

    expect(!result.ok && result.error.kind).toBe("invalid_request");
    expect(requests).toHaveLength(0);
  });

  it("runs ad-hoc specs in parallel and returns a tuple", async () => {
    const { client, requests } = capturingClient((request) =>
      request.path.endsWith("/tags")
        ? { body: [{ id: "t1" }] }
        : { body: [], headers: { "content-range": "*/7" } },
    );

    const db = betterSupabase.connect(client);

    const result = await db.$many([
      betterSupabase.spec.tags.list({ select: ["id"] }),
      betterSupabase.spec.notes.count(),
    ]);

    expect(result.ok && result.data).toEqual([[{ id: "t1" }], 7]);
    expect(requests).toHaveLength(2);
    expect(db.$stats().waves).toBe(1);
  });
});

describe("db.$many with Executor.batch", () => {
  it("sends ad-hoc specs as one batch", async () => {
    const executor = fakeExecutor();

    const result = await betterSupabase
      .connect(executor)
      .$many([
        betterSupabase.spec.tags.list({ select: ["id"] }),
        betterSupabase.spec.notes.count(),
      ]);

    expect(result.ok && result.data).toEqual([[{ id: "tags" }], 3]);
    expect(executor.batches).toHaveLength(1);
    expect(executor.batches[0]!.map((op) => op.table.key)).toEqual([
      "tags",
      "notes",
    ]);
    expect(executor.executed).toHaveLength(0);
  });

  it("binds read-set parameters instead of calling a function", async () => {
    const executor = fakeExecutor();

    const result = await betterSupabase
      .connect(executor)
      .$many(chrome, {
        organizationId: USER,
        kinds: ["call", "email"],
        search: "ac",
      });

    expect(result.ok).toBe(true);
    expect(executor.batches).toHaveLength(1);

    const text = JSON.stringify(executor.batches[0]);

    expect(text).toContain(USER);
    expect(text).toContain("email");
    expect(text).not.toContain("\\u0000");
  });
});

describe("batchingExecutor", () => {
  it("waits for every reader, and batches a second round separately", async () => {
    const executor = fakeExecutor();

    const batcher = batchingExecutor(
      executor as Executor & { batch: NonNullable<Executor["batch"]> },
      2,
    );

    const op = await captureOp();
    const context = { errorMappers: [] };

    const first = (async () => {
      await batcher.executor.execute(op, context);
      await batcher.executor.execute(op, context);
      batcher.done();
    })();

    const second = (async () => {
      await batcher.executor.execute(op, context);
      batcher.done();
    })();

    await Promise.all([first, second]);

    expect(executor.batches.map((batch) => batch.length)).toEqual([2, 1]);
  });

  it("aborts the batch only once every reader has aborted", async () => {
    const signals: (AbortSignal | undefined)[] = [];
    let release = (): void => {};

    const held = new Promise<void>((resolve) => {
      release = resolve;
    });

    const base = {
      name: "held",
      execute: async () => ok({ rows: [], count: 0 }),
      batch: async (
        ops: readonly Operation[],
        context: { signal?: AbortSignal },
      ) => {
        signals.push(context.signal);
        await held;

        return ops.map(() => ok({ rows: [], count: 0 }));
      },
    };

    const batcher = batchingExecutor(base, 2);
    const op = await captureOp();
    const a = new AbortController();
    const b = new AbortController();

    const first = batcher.executor.execute(op, {
      errorMappers: [],
      signal: a.signal,
    });

    const second = batcher.executor.execute(op, {
      errorMappers: [],
      signal: b.signal,
    });

    const batchSignal = signals[0];
    a.abort();

    expect(await first).toMatchObject({ error: { kind: "aborted" } });
    expect(batchSignal?.aborted).toBe(false);

    b.abort();

    expect(batchSignal?.aborted).toBe(true);
    expect(await second).toMatchObject({ error: { kind: "aborted" } });

    release();
  });

  it("sends no signal when a reader has none", async () => {
    const signals: (AbortSignal | undefined)[] = [];

    const base = {
      name: "plain",
      execute: async () => ok({ rows: [], count: 0 }),
      batch: async (
        ops: readonly Operation[],
        context: { signal?: AbortSignal },
      ) => {
        signals.push(context.signal);

        return ops.map(() => ok({ rows: [], count: 0 }));
      },
    };

    const batcher = batchingExecutor(base, 2);
    const op = await captureOp();
    await Promise.all([
      batcher.executor.execute(op, {
        errorMappers: [],
        signal: new AbortController().signal,
      }),
      batcher.executor.execute(op, { errorMappers: [] }),
    ]);

    expect(signals).toEqual([undefined]);
  });
});

async function captureOp(): Promise<Operation> {
  let seen: Operation | undefined;
  await betterSupabase
    .connect({
      name: "capture",
      execute: async (op) => {
        seen = op;

        return ok({ rows: [], count: 0 });
      },
    })
    .tags.count();

  return seen!;
}

describe("function reads in a read set", () => {
  const overview = defineReadSet(
    betterSupabase,
    "customer_overview",
    { params: { status: "text" } },
    (s, p) => ({
      total: s.customers.count(),
      byStatus: s.$fn.customers_by_status({ p_limit: 5, p_status: p.status }),
      counts: s.$fn.customer_note_counts({ p_customer_ids: ["c1"] }),
    }),
  );

  it("compiles a call into the function with named arguments", async () => {
    const { sql } = await compileReadSet(overview);

    expect(sql).toContain(
      `'byStatus', (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from "public"."customers_by_status"("p_limit" => 5, "p_status" => ((p->>'status')::text)) f)`,
    );
    expect(sql).toContain(`'counts', (select coalesce(jsonb_agg(to_jsonb(f))`);
  });

  it("refuses a volatile function and an unknown one", () => {
    expect(() =>
      defineReadSet(betterSupabase, "bad_write", {}, (s) => ({
        // SAFETY: the test passes arguments of the wrong shape on purpose.
        write: s.$fn.import_customer({} as never),
      })),
    ).toThrow(/volatile/);

    expect(() =>
      defineReadSet(betterSupabase, "bad_name", {}, (s) => ({
        // SAFETY: the test calls a function the schema lacks on purpose.
        nope: s.$fn["nope" as keyof typeof s.$fn]({} as never),
      })),
    ).toThrow(/unknown function "nope"/);
  });

  it("decodes each function result like db.$rpc over PostgREST", async () => {
    const { client, requests } = capturingClient(() => ({
      body: {
        total: { rows: [], count: 2 },
        byStatus: [{ id: "c1", organization_id: USER, name: "Acme" }],
        counts: [{ customer_id: "c1", last_note_at: null, note_count: 3 }],
      },
    }));

    const result = await betterSupabase
      .connect(client)
      .$many(overview, { status: "active" });

    expect(requests).toHaveLength(1);
    expect(result.ok && result.data.total).toBe(2);
    expect(result.ok && result.data.byStatus[0]).toMatchObject({
      organizationId: USER,
    });
    expect(result.ok && result.data.counts).toEqual([
      { customerId: "c1", lastNoteAt: null, noteCount: "3" },
    ]);
  });

  it("leaves the tables of a function call out of readSetTables", () => {
    expect(readSetTables(overview)).toEqual(["customers"]);
  });
});

describe("block reads and record summaries in a read set", () => {
  const reads = {
    customers: {
      byStatus: blockRead<{ status: string }, { readonly total: number }>(
        "customers_by_status",
        { status: "p_status" },
        ["customers"],
      ),
    },
  };

  const withSummary = createSupabase(
    defineSchema({
      ...meta,
      functions: {
        ...meta.functions,
        record_summary: {
          ...meta.functions["customers_by_status"]!,
          volatility: "stable",
          returnsSet: false,
        },
      },
    }),
  );

  const page = defineReadSet(
    withSummary,
    "customer_page",
    { params: { status: "text", id: "text" }, blocks: reads },
    (s, p) => ({
      list: s.blocks.customers.byStatus({ status: p.status }),
      header: s.record("customer", p.id, { sections: ["comments"] }),
    }),
  );

  it("maps block read arguments to the function's parameters", async () => {
    const { sql } = await compileReadSet(page);

    expect(sql).toContain(
      `"public"."customers_by_status"("p_status" => ((p->>'status')::text)) f`,
    );
  });

  it("lists the tables a block read declares in readSetTables", () => {
    expect(readSetTables(page).toSorted()).toEqual(["customers"]);
  });

  it("compiles s.record into a record_summary call", async () => {
    const { sql } = await compileReadSet(page);

    expect(sql).toContain(
      `'header', to_jsonb("public"."record_summary"("subject_type" => 'customer', "subject_id" => ((p->>'id')::text), "sections" => '{"comments"}'))`,
    );
  });
});

describe("nested includes", () => {
  const nested = defineReadSet(
    betterSupabase,
    "customer_detail",
    { params: { id: "uuid" } },
    (s, p) => ({
      customer: s.customers.list({
        select: ["id", "name"],
        where: { id: p.id },
        include: {
          organization: { select: ["name"] },
          notes: {
            select: ["id"],
            limit: 3,
            include: { customer: { select: ["id"] } },
          },
          customerTags: {
            select: ["tagId"],
            include: { tag: { select: ["name"] } },
          },
        },
        limit: 1,
      }),
    }),
  );

  it("compiles to correlated subqueries, one level inside the next", async () => {
    const { sql } = await compileReadSet(nested);

    expect(sql).toContain(
      `'organization', (select json_build_object('name', t1."name") from "public"."organizations" as t1`,
    );
    expect(sql).toContain(
      `'customer', (select json_build_object('id', t3."id") from "public"."customers" as t3`,
    );
    expect(sql).toContain(
      `'tag', (select json_build_object('name', t5."name") from "public"."tags" as t5`,
    );
    expect(sql).toContain(`where t0."id" = ((p->>'id')::uuid)`);
  });
});

describe("auth.can gates", () => {
  const gated = defineReadSet(
    betterSupabase,
    "gated",
    { params: { organizationId: "uuid" } },
    (s, p, auth) => ({
      open: s.customers.count(),
      current: s.when(auth.can("customer.read"), s.customers.count()),
      other: s.when(
        auth.can("customer.write", { id: p.organizationId }),
        s.notes.count(),
      ),
    }),
  );

  it("wraps a gated entry in a case on better_supabase.can", async () => {
    const { sql } = await compileReadSet(gated);

    expect(sql).toContain(
      `'current', case when (select better_supabase.can('tenant', better_supabase.current_tenant_id(), 'customer.read')) then jsonb_build_object(`,
    );
    expect(sql).toContain(
      `'other', case when (select better_supabase.can('tenant', ((p->>'organizationId')::uuid), 'customer.write')) then`,
    );
    expect(sql).toContain(`else null end`);
    expect(sql).not.toContain(`'open', case`);
  });

  it("decodes a gated-off entry to null over PostgREST", async () => {
    const { client } = capturingClient(() => ({
      body: {
        open: { rows: [], count: 5 },
        current: null,
        other: { rows: [], count: 2 },
      },
    }));

    const result = await betterSupabase
      .connect(client)
      .$many(gated, { organizationId: USER });

    expect(result.ok && result.data).toEqual({
      open: 5,
      current: null,
      other: 2,
    });
  });

  it("checks each gate once on a batch executor and skips refused entries", async () => {
    const calls: { name: string; args: unknown }[] = [];

    const executor: Executor = {
      ...fakeExecutor(),
      rpc: (name, args) => {
        calls.push({ name, args });

        return Promise.resolve(
          ok(
            name === "current_tenant_id"
              ? USER
              : (args as { permission?: string }).permission ===
                  "customer.read",
          ),
        );
      },
    };

    const result = await betterSupabase
      .connect(executor, { claims: { sub: USER } })
      .$many(gated, { organizationId: USER });

    expect(result.ok && result.data.current).toBeTypeOf("number");
    expect(result.ok && result.data.other).toBeNull();
    expect(calls.map((call) => call.name)).toEqual([
      "current_tenant_id",
      "can",
      "can",
    ]);
  });
});

describe("readSet.parse", () => {
  const set = defineReadSet(betterSupabase, "parsed", {}, (s, _p, auth) => ({
    names: s.customers.list({ select: ["id"] }),
    total: s.customers.count(),
    gated: s.when(auth.can("customer.read"), s.customers.count()),
  }));

  it("accepts the shape $many returns, with a refused gate as null", () => {
    const parsed = set.parse({ names: [{ id: "1" }], total: 2, gated: null });

    expect(parsed.ok).toBe(true);
  });

  it("names each entry that has the wrong shape", () => {
    const parsed = set.parse({ names: {}, total: "2", gated: 3 });

    expect(parsed.ok).toBe(false);
    expect(!parsed.ok && parsed.error.message).toBe(
      'read set "parsed": names must be an array, total must be a number',
    );
    expect(set.parse(null).ok).toBe(false);
  });
});

describe("defineReadSet over an app built from a block set", () => {
  const probe = defineBlock({
    name: "probe",
    create: () => ({ ping: (): string => "pong" }),
    category: "work",
  });

  const blockSet = defineBlocks(
    { probe: { schema: "better_supabase", api: "api", options: {} } } as const,
    { probe },
  );

  const withBlocks = createSupabase(schema).blocks(blockSet);

  it("builds the same read set as the app without blocks", () => {
    const build = (s: {
      customers: {
        count: () => ReturnType<typeof betterSupabase.spec.customers.count>;
      };
    }) => ({ customers: s.customers.count() });

    const lean = defineReadSet(betterSupabase, "block_set_probe", {}, build);
    const full = defineReadSet(withBlocks, "block_set_probe", {}, build);

    expect(full.functionName).toBe(lean.functionName);
    expect(Object.keys(full.specs)).toEqual(Object.keys(lean.specs));

    expectTypeOf(full.name).toEqualTypeOf<"block_set_probe">();
  });
});
