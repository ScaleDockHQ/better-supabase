import { createClient } from "@supabase/supabase-js";
import { afterAll, describe, expect, it } from "vitest";

import type { Operation } from "../../src/ir/types.ts";
import type { TableMeta } from "../../src/schema/types.ts";

import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { defineListQuery, UNSET } from "../../src/list/index.ts";
import { createPostgres, postgresExecutor } from "../../src/postgres/index.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { signLocalJwt } from "../../src/testing/local-key.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { stackDbUrl, stackUrl } from "./stack-env.ts";

const url = stackUrl();
const dbUrl = stackDbUrl();

const publishableKey =
  process.env["SUPABASE_PUBLISHABLE_KEY"] ??
  "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH";

const ACME = "00000000-0000-4000-8000-000000000001";
const USER = "00000000-0000-4000-8000-0000000000ff";
const ROAD_RUNNER = "00000000-0000-4000-8000-00000000a001";

async function reachable(): Promise<boolean> {
  try {
    const response = await fetch(`${url}/rest/v1/`, {
      headers: { apikey: publishableKey },
      signal: AbortSignal.timeout(1000),
    });

    return response.status < 500;
  } catch {
    return false;
  }
}

const live = await reachable();

describe.skipIf(!live)("Postgres executor", async () => {
  const postgres = createPostgres({ connectionString: dbUrl, max: 4 });

  afterAll(() => postgres.end());

  const claims = { sub: USER, role: "authenticated", tenant_id: ACME };

  const betterSupabase = createSupabase(schema)
    .use(trashExtension())
    .use(membershipsExtension());

  const rest = betterSupabase.connect(
    createClient(url, publishableKey, {
      accessToken: () => signLocalJwt(claims),
    }),
    { claims },
  );

  const sql = betterSupabase.connect(
    postgresExecutor(postgres.asUser(claims)),
    { claims },
  );

  const customerList = defineListQuery(betterSupabase, "customers", {
    count: "exact",
    search: ["name", "kvk"],
    facets: { status: "status", kvk: "kvk" },
    sorts: { name: [{ name: "asc" }, { id: "asc" }] },
    defaultSort: "name",
    facetCounts: true,
  });

  const queries: [
    string,
    (db: typeof rest | typeof sql) => Promise<unknown>,
  ][] = [
    [
      "columns and order",
      (db) =>
        db.customers
          .list({
            select: ["id", "name", "status", "createdAt"],
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "text operators",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: { name: { contains: "run" }, kvk: { not: null } },
          })
          .orThrow(),
    ],
    [
      "json paths and json array containment",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: {
              OR: [
                { metadata: { path: ["tier"], in: ["gold", "bronze"] } },
                { metadata: { path: ["missing"], isNull: false } },
              ],
              AND: [{ metadata: { contains: { tags: ["vip"] } } }],
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "a sort by a to-one relation",
      (db) =>
        db.notes
          .list({
            select: ["id", "body"],
            orderBy: [{ customer: { name: "desc" } }, { id: "asc" }],
          })
          .orThrow(),
    ],
    [
      "a sort by an included to-one relation",
      (db) =>
        db.notes
          .page({
            select: ["id"],
            include: { customer: { select: ["name"] } },
            orderBy: [{ customer: { name: "asc" } }, { id: "desc" }],
            size: 2,
            page: 2,
          })
          .orThrow(),
    ],
    [
      "regular expressions",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: {
              OR: [
                { name: { imatch: "^road" } },
                { kvk: { match: "^10[0-9]2$" } },
              ],
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "OR and NOT",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: {
              OR: [{ status: "lead" }, { kvk: "1001" }],
              NOT: { name: "x" },
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "some / none / every",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: {
              notes: { some: {} },
              locations: { every: { isPrimary: true } },
              customerTags: { none: { tag: { color: "red" } } },
            },
          })
          .orThrow(),
    ],
    [
      "to-one filters",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: { organization: { slug: "acme" }, primaryContact: null },
          })
          .orThrow(),
    ],
    [
      "relations inside OR",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            where: {
              OR: [
                { status: "lead" },
                { notes: { some: { kind: "meeting" } } },
              ],
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "nested includes",
      (db) =>
        db.customers
          .list({
            select: ["id", "metadata"],
            include: {
              organization: { select: ["slug"] },
              primaryContact: { select: ["email"] },
              notes: {
                select: ["id", "kind", "body", "createdAt"],
                orderBy: { createdAt: "desc" },
                limit: 2,
              },
              customerTags: {
                select: ["tagId"],
                include: { tag: { select: ["name", "color"] } },
              },
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "count",
      (db) => db.customers.count({ where: { status: "active" } }).orThrow(),
    ],
    [
      "relation aggregates",
      (db) =>
        db.customers
          .list({
            select: ["id"],
            include: {
              _sum: { notes: { id: true } },
              _max: { notes: { createdAt: true, kind: true } },
              _count: { notes: true },
            },
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "grouped aggregate",
      (db) =>
        db.customers
          .aggregate({
            groupBy: ["status"],
            _count: true,
            _min: { createdAt: true },
            orderBy: { status: "asc" },
          })
          .orThrow(),
    ],
    [
      "aggregate sorted by count",
      (db) =>
        db.customers
          .aggregate({
            groupBy: ["status"],
            _count: true,
            orderBy: [{ _count: "asc" }, { status: "desc" }],
          })
          .orThrow(),
    ],
    [
      "single aggregate",
      (db) =>
        db.notes
          .aggregate({ _count: true, _sum: { id: true }, _avg: { id: true } })
          .orThrow(),
    ],
    [
      "offset page",
      (db) =>
        db.customers
          .page({
            select: ["id"],
            page: 1,
            size: 1,
            count: "exact",
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "offset window with a total",
      (db) =>
        db.customers
          .page({
            select: ["id"],
            offset: 1,
            limit: 2,
            count: "exact",
            orderBy: { name: "asc" },
          })
          .orThrow(),
    ],
    [
      "offset window past the last row",
      (db) =>
        db.customers
          .page({ select: ["id"], offset: 10_000, limit: 2, count: "exact" })
          .orThrow(),
    ],
    [
      "cursor page",
      (db) =>
        db.customers
          .page({
            select: ["id", "name"],
            after: null,
            size: 1,
            orderBy: { name: "desc" },
          })
          .orThrow(),
    ],
    [
      "findById",
      (db) =>
        db.customers.get(ROAD_RUNNER, { select: ["name", "status"] }).orThrow(),
    ],
    [
      "list query with hostile search and unset facet",
      (db) =>
        customerList
          .run(
            db,
            customerList.parse({
              q: 'r%,(a)_"\\',
              facets: { status: ["active", "lead"], kvk: [UNSET, "1001"] },
            }).value!,
            { select: ["id", "name"] },
          )
          .orThrow(),
    ],
    [
      "list query search",
      (db) =>
        customerList
          .run(
            db,
            customerList.parse(new URLSearchParams("q=road&sort=name")).value!,
          )
          .orThrow(),
    ],
  ];

  it("aggregates only the rows RLS and plugins let the caller see", async () => {
    for (const db of [rest, sql]) {
      const groups = await db.customers
        .aggregate({ groupBy: ["status"], _count: true })
        .orThrow();

      const total = groups.reduce((sum, group) => sum + group._count, 0);

      expect(total).toBe(await db.customers.count().orThrow());

      const sorted = await db.customers
        .aggregate({
          groupBy: ["status"],
          _count: true,
          orderBy: [{ _count: "desc" }, { status: "asc" }],
        })
        .orThrow();

      const counts = sorted.map((group) => group._count);

      expect(counts).toEqual(counts.toSorted((a, b) => b - a));

      const [roadRunner] = await db.customers
        .list({
          select: ["id"],
          where: { id: ROAD_RUNNER },
          include: { _count: { notes: true }, _max: { notes: { id: true } } },
        })
        .orThrow();

      expect(roadRunner?._count.notes).toBeGreaterThan(0);
      expect(roadRunner?._max.notes.id).toEqual(expect.any(String));
    }
  });

  it("sorts groups by a measure in SQL and refuses it on PostgREST", async () => {
    const args = {
      groupBy: ["customerId"],
      _max: { id: true },
      orderBy: [{ _max: { id: "desc" } }],
    } as const;

    const groups = await sql.notes.aggregate(args).orThrow();
    const maxima = groups.map((group) => Number(group._max.id ?? 0));

    expect(maxima).toEqual(maxima.toSorted((a, b) => b - a));

    const refused = await rest.notes.aggregate(args);

    expect(refused.error).toMatchObject({ kind: "invalid_request" });
  });

  it("walks every row by cursor over a nullable sort column", async () => {
    for (const direction of ["asc", "desc"] as const) {
      for (const db of [rest, sql]) {
        const expected = await db.customers
          .list({
            select: ["id"],
            // The example app's seed adds clients without a registration number.
            where: { kvk: { not: null } },
            orderBy: [{ primaryContactId: direction }, { id: direction }],
          })
          .orThrow();

        // Anvil Supplies has no primary contact; Road Runner has one.
        expect(expected).toHaveLength(2);

        const walked: unknown[] = [];
        let after: string | null = null;

        do {
          const page: { items: { id: string }[]; nextCursor: string | null } =
            await db.customers
              .page({
                select: ["id"],
                where: { kvk: { not: null } },
                orderBy: { primaryContactId: direction },
                size: 1,
                after,
              })
              .orThrow();

          walked.push(...page.items);
          after = page.nextCursor;
        } while (after !== null);

        expect(walked).toEqual(expected);
      }
    }
  });

  it.each(queries)("matches PostgREST: %s", async (_name, run) => {
    expect(await run(sql)).toEqual(await run(rest));
  });

  it("hides other tenants through RLS", async () => {
    const other = betterSupabase.connect(
      postgresExecutor(
        postgres.asUser({
          sub: USER,
          role: "authenticated",
          tenant_id: "00000000-0000-4000-8000-000000000002",
        }),
      ),
      { tenant: "00000000-0000-4000-8000-000000000002" },
    );

    const rows = await other.customers.list({ select: ["name"] }).orThrow();

    expect(rows).toEqual([{ name: "Initech" }]);
  });

  it("writes with RETURNING, maps conflicts and supports relation filters in updateMany", async () => {
    const created = await sql.customers
      .create({ name: "SQL Co", kvk: "sql-1" } as never, {
        select: ["id", "organizationId", "status"],
      })
      .orThrow();

    expect(created).toMatchObject({ organizationId: ACME, status: "lead" });

    const duplicate = await sql.customers.create({
      name: "Dup",
      kvk: "sql-1",
    } as never);

    expect(duplicate.error).toMatchObject({
      kind: "conflict",
      constraint: "customers_organization_id_kvk_key",
    });

    const updated = await sql.customers
      .update(
        { where: { id: created.id, notes: { none: {} } } },
        { status: "active" },
      )
      .orThrow();

    expect(updated).toEqual({ count: 1 });

    const upserted = await sql.customers
      .upsert({ name: "SQL Co 2", kvk: "sql-1" } as never, {
        onConflict: "customers_organization_id_kvk_key",
        select: ["id", "name", "status"],
      })
      .orThrow();

    expect(upserted).toEqual({
      id: created.id,
      name: "SQL Co 2",
      status: "active",
    });

    await sql.customers.delete(created.id, { hard: true }).orThrow();

    expect(
      (await sql.customers.delete(created.id, { hard: true })).error?.kind,
    ).toBe("not_found");
  });

  it("splits a large createMany under the parameter limit, all or nothing", async () => {
    // 3 columns per row, so 22,000 rows need 66,000 parameters: two statements.
    const rows = Array.from({ length: 22_000 }, (_, index) => ({
      name: `bulk-${index}`,
      color: "blue",
    }));

    await expect(
      postgres.transaction(
        async (tx) => {
          const db = betterSupabase.connect(postgresExecutor(tx), { claims });

          expect(
            await db.tags.create(rows as never, { returning: false }).orThrow(),
          ).toEqual({ count: 22_000 });

          throw new Error("roll back");
        },
        { claims },
      ),
    ).rejects.toThrow("roll back");

    const duplicate = await sql.tags.create([...rows, rows[0]!] as never, {
      returning: false,
    });

    expect(duplicate.error?.kind).toBe("conflict");
    expect(
      await sql.tags
        .count({ where: { name: "bulk-0" } })
        .map((n) => n > 0)
        .orThrow(),
    ).toBe(false);
  });

  it("calls functions with $rpc like PostgREST", async () => {
    const calls = [
      (db: typeof rest | typeof sql) =>
        db.$rpc("customers_by_status", { p_status: "active", p_limit: 5 }),
      (db: typeof rest | typeof sql) =>
        db.$rpc("customer_note_counts", { p_customer_ids: [ROAD_RUNNER] }),
      (db: typeof rest | typeof sql) =>
        db.$rpc("rs_workspace_summary", { p: { userId: USER } }),
      (db: typeof rest | typeof sql) =>
        db.$rpc("customer_note_counts", { p_customer_ids: ["nope"] }),
    ];

    const results = [];

    for (const call of calls) {
      const [overRest, overSql] = await Promise.all([call(rest), call(sql)]);

      expect(overSql.ok).toBe(overRest.ok);
      expect(overSql.data).toEqual(overRest.data);
      expect(overSql.error?.kind).toBe(overRest.error?.kind);

      results.push(overSql);
    }

    expect(results.map((result) => result.ok)).toEqual([
      true,
      true,
      true,
      false,
    ]);
    expect(results[0]!.data).not.toEqual([]);
    expect(results[1]!.data).toEqual([
      expect.objectContaining({ customerId: ROAD_RUNNER }),
    ]);
    expect(results[2]!.data).toMatchObject({ customers: { rows: [] } });
    expect(results[3]!.error?.kind).toBe("invalid_input");
  });

  it("casts codec columns of $rpc results to text over both executors", async () => {
    const counts = schema.meta.functions["customer_note_counts"]!;

    const coded = createSupabase(
      defineSchema({
        ...schema.meta,
        functions: {
          ...schema.meta.functions,
          customer_note_counts: {
            ...counts,
            result: {
              columns: [
                { db: "customer_id", name: "customerId" },
                { db: "note_count", name: "noteCount", codec: "bigint" },
                { db: "last_note_at", name: "lastNoteAt", codec: "instant" },
              ],
            },
          },
        },
      }),
    );

    const args = { p_customer_ids: [ROAD_RUNNER] };

    const [overRest, overSql] = await Promise.all([
      coded
        .connect(
          createClient(url, publishableKey, {
            accessToken: () => signLocalJwt(claims),
          }),
          { claims },
        )
        .$rpc("customer_note_counts", args)
        .orThrow(),
      coded
        .connect(postgresExecutor(postgres.asUser(claims)), { claims })
        .$rpc("customer_note_counts", args)
        .orThrow(),
    ]);

    expect(overRest).toEqual([
      {
        customerId: ROAD_RUNNER,
        noteCount: 3n,
        lastNoteAt: expect.any(Temporal.Instant),
      },
    ]);
    expect(overSql).toEqual(overRest);
  });

  it("calls functions without generated metadata over Postgres", async () => {
    const probe = `bsb_rpc_probe_${String(Date.now())}`;
    await postgres.admin.queryRaw(`
      create function public.${probe}_scalar(n integer) returns integer language sql as 'select n * 2';
      create function public.${probe}_set(n integer) returns setof integer language sql as 'select generate_series(1, n)';
      create function public.${probe}_void(note text) returns void language sql as 'select';
      create function public.${probe}_raise() returns integer language plpgsql as $$ begin raise exception 'Nope' using hint = 'PROBE'; end; $$;
      grant execute on function public.${probe}_scalar(integer), public.${probe}_set(integer), public.${probe}_void(text), public.${probe}_raise() to authenticated;
    `);

    try {
      const executor = postgresExecutor(postgres.asUser(claims));

      const call = (name: string, args: Record<string, unknown> = {}) =>
        executor.rpc!(name, args, { schema: "public", errorMappers: [] });

      expect(await call(`${probe}_scalar`, { n: 21 })).toMatchObject({
        ok: true,
        data: 42,
      });
      expect(await call(`${probe}_set`, { n: 3 })).toMatchObject({
        ok: true,
        data: [1, 2, 3],
      });
      expect(await call(`${probe}_void`, { note: "x" })).toMatchObject({
        ok: true,
        data: null,
      });
      expect(await call(`${probe}_raise`)).toMatchObject({
        ok: false,
        error: { kind: "raised", message: "Nope", hint: "PROBE" },
      });
      expect(await call(`${probe}_missing`)).toMatchObject({
        ok: false,
        error: { kind: "invalid_request" },
      });
    } finally {
      await postgres.admin.queryRaw(`
        drop function if exists public.${probe}_scalar(integer);
        drop function if exists public.${probe}_set(integer);
        drop function if exists public.${probe}_void(text);
        drop function if exists public.${probe}_raise();
      `);
    }
  });

  it("runs several operations in one transaction", async () => {
    await expect(
      postgres.transaction(
        async (tx) => {
          const db = betterSupabase.connect(postgresExecutor(tx), { claims });
          await db.tags
            .create({ name: "tx-tag" } as never, { returning: false })
            .orThrow();
          throw new Error("roll back");
        },
        { claims },
      ),
    ).rejects.toThrow("roll back");
    expect(
      await sql.tags
        .count({ where: { name: "tx-tag" } })
        .map((n) => n > 0)
        .orThrow(),
    ).toBe(false);
  });

  it("writes arrays, objects, scalars and null to json columns and keeps text[] arrays", async () => {
    const column = (db: string, type: string, flags = {}) => ({
      db,
      type,
      nullable: true,
      hasDefault: false,
      ...flags,
    });

    const table: TableMeta = {
      key: "jsonWrites",
      name: "json_writes",
      schema: "pg_temp",
      kind: "table",
      columns: {
        id: column("id", "int4"),
        doc: column("doc", "jsonb", { json: true }),
        raw: column("raw", "json", { json: true }),
        tags: column("tags", "text", { array: true }),
        docs: column("docs", "jsonb", { array: true, json: true }),
      },
      primaryKey: ["id"],
      uniqueKeys: {},
      relations: {},
      flags: {},
    };

    const returning = {
      columns: ["id", "doc", "raw", "tags", "docs"].map((name) => ({
        alias: name,
        column: name,
      })),
      includes: [],
    };

    const parts = [{ type: "text", text: "hi" }];

    const values: [unknown, unknown][] = [
      [["a", 1], parts],
      [parts, [parts]],
      [{ a: { b: [1, null] } }, { nested: { list: parts } }],
      ["hi", "there"],
      [null, null],
    ];

    const written = await postgres.transaction(async (tx) => {
      await tx.queryRaw(
        "create temp table json_writes (id int primary key, doc jsonb, raw json, tags text[], docs jsonb[]) on commit drop",
      );
      const executor = postgresExecutor(tx);

      const run = async (op: Operation) => {
        const result = await executor.execute(op, { errorMappers: [] });

        if (!result.ok) {
          throw new Error(result.error.message);
        }

        return result.data.rows;
      };

      const inserted = await run({
        kind: "insert",
        table,
        rows: values.map(([doc, raw], id) => ({
          id,
          doc,
          raw,
          tags: ["x", "y"],
          docs: [doc, parts],
        })),
        returning,
        onConflict: undefined,
        defaultToNull: false,
      });

      const updated = await run({
        kind: "update",
        table,
        set: { doc: [parts], raw: "s", tags: ["z"] },
        where: { kind: "column", column: "id", op: "eq", value: 0 },
        returning,
      });

      const upserted = await run({
        kind: "insert",
        table,
        rows: [{ id: 1, doc: [3, "four"], docs: null }],
        returning,
        onConflict: { columns: ["id"], action: "update" },
        defaultToNull: false,
      });

      const matched = await run({
        kind: "select",
        table,
        selection: returning,
        where: { kind: "column", column: "doc", op: "eq", value: [3, "four"] },
        orderBy: [],
        limit: undefined,
        offset: undefined,
        count: undefined,
        head: false,
        single: undefined,
      });

      return { inserted, updated, upserted, matched };
    });

    expect(written.inserted).toEqual(
      values.map(([doc, raw], id) => ({
        id,
        doc,
        raw,
        tags: ["x", "y"],
        docs: [doc, parts],
      })),
    );
    expect(written.updated).toEqual([
      { id: 0, doc: [parts], raw: "s", tags: ["z"], docs: [["a", 1], parts] },
    ]);
    expect(written.upserted).toEqual([
      { id: 1, doc: [3, "four"], raw: [parts], tags: ["x", "y"], docs: null },
    ]);
    expect(written.matched).toEqual(written.upserted);
  });
});
