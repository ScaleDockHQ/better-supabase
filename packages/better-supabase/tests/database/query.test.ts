import { describe, expect, it } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import {
  and,
  asc,
  avg,
  count,
  createDatabase,
  desc,
  eq,
  exists,
  gt,
  isIn,
  like,
  max,
  min,
  neq,
  scalar,
  sql,
  sum,
} from "../../src/database/index.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import { fakePgPool } from "../fixtures/fake-pg-pool.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { claims, plainDatabase, statements } from "./databases.ts";

const db = plainDatabase().database.as(claims);

const message = async (query: {
  toSql(): PromiseLike<{ readonly error: { message: string } | null }>;
}): Promise<string | undefined> => (await query.toSql()).error?.message;

/** Reads a name the types don't know, as JavaScript can. */
const at = (value: object, name: string): never =>
  (value as Record<string, never>)[name]!;

describe("select", () => {
  it("quotes names and numbers parameters", async () => {
    const { text, params } = await db.$sql
      .from("customers", { as: "c" })
      .innerJoin("organizations", (t) =>
        eq(t.organizations.id, t.c.organizationId),
      )
      .leftJoin("notes", (t) =>
        and(eq(t.notes.customerId, t.c.id), eq(t.notes.kind, "call")),
      )
      .select((t) => ({
        organization: t.organizations.name,
        calls: count(t.notes.id),
        last: max(t.notes.createdAt),
      }))
      .where((t) => eq(t.c.status, "active"))
      .where((t) => and(like(t.c.name, "A%"), neq(t.notes.kind, "email")))
      .groupBy((t) => t.organizations.name)
      .having((t) => gt(count(t.notes.id), 2))
      .orderBy((_t, output) => [
        desc(output.calls, { nulls: "last" }),
        asc(output.organization),
      ])
      .limit(10)
      .offset(20)
      .toSql()
      .orThrow();

    expect(text).toBe(
      'select row_to_json(r) as "row" from (' +
        'select t1."name" as "organization", count(t2."id") as "calls", max(t2."created_at") as "last"' +
        ' from "public"."customers" as t0' +
        ' inner join "public"."organizations" as t1 on (t1."id" = t0."organization_id")' +
        ' left join "public"."notes" as t2 on ((t2."customer_id" = t0."id") and (t2."kind" = $1))' +
        ' where (t0."status" = $2 and (t0."name" like $3 and (t2."kind" <> $4)))' +
        ' group by t1."name" having (count(t2."id") > $5)' +
        ' order by "calls" desc nulls last, "organization" asc limit 10 offset 20) as r',
    );
    expect(params).toEqual(["call", "active", "A%", "email", 2]);
  });

  it("reads exact columns as text, outside the sort", async () => {
    const { text } = await db.$sql
      .from("notes")
      .select((t) => ({ id: t.notes.id, body: t.notes.body }))
      .orderBy((_t, output) => asc(output.id))
      .toSql()
      .orThrow();

    expect(text).toBe(
      'select row_to_json(r) as "row" from (select q."id"::text as "id", q."body" as "body" from (' +
        'select t0."id" as "id", t0."body" as "body" from "public"."notes" as t0 order by "id" asc) as q) as r',
    );
  });

  it("returns every readable column without select()", async () => {
    const { text } = await db.$sql.from("projects").toSql().orThrow();

    expect(text).toContain('"budget_minor" as "budgetMinor"');
    // Signed-in users can't read the column.
    expect(text).not.toContain("internal_notes");
  });

  it("spreads a table's columns and leaves out the ones nobody can read", async () => {
    const { text } = await db.$sql
      .from("projects")
      .select((t) => ({ ...t.projects, label: t.projects.name }))
      .toSql()
      .orThrow();

    expect(text).toContain('as "budgetMinor"');
    expect(text).toContain('as "label"');
    expect(text).not.toContain("internal_notes");
  });

  it("is immutable: a shared query can be extended twice", async () => {
    const base = db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id }));

    const first = base.where((t) => eq(t.customers.status, "active"));
    const second = base.where((t) => eq(t.customers.status, "lead"));

    expect((await base.toSql().orThrow()).params).toEqual([]);
    expect((await first.toSql().orThrow()).params).toEqual(["active"]);
    expect((await second.toSql().orThrow()).params).toEqual(["lead"]);
  });

  it("keeps the columns of a query apart from those of its subquery", async () => {
    const { text } = await db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id }))
      .where((t) =>
        exists(
          db.$sql
            .from("customers")
            .where((inner) => gt(inner.customers.name, t.customers.name)),
        ),
      )
      .toSql()
      .orThrow();

    expect(text).toContain('where (t1."name" > t0."name")');
  });

  it("renders a with query once, however often it is read", async () => {
    const active = db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id }))
      .where((t) => eq(t.customers.status, "active"));

    const { text, params } = await db.$sql
      .with("active", active)
      .from("active", { as: "a" })
      .innerJoin("active", (t) => neq(t.b.id, t.a.id), { as: "b" })
      .toSql()
      .orThrow();

    expect(text.startsWith("with w0 as (select")).toBe(true);
    expect(text.match(/"public"\."customers"/g)).toHaveLength(1);
    expect(params).toEqual(["active"]);
  });

  it("matches the sides of a set operation by name", async () => {
    const left = db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id, name: t.customers.name }));

    const right = db.$sql
      .from("organizations")
      .select((t) => ({ name: t.organizations.name, id: t.organizations.id }));

    const { text } = await left
      .unionAll(right)
      .orderBy((output) => asc(output.name))
      .toSql()
      .orThrow();

    expect(text).toContain(
      '(select t1."id" as "id", t1."name" as "name" from "public"."organizations" as t1) order by "name" asc',
    );

    // SAFETY: the types refuse this; JavaScript doesn't.
    const other = db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id })) as unknown as typeof left;

    expect(await message(left.union(other))).toContain("the same columns");

    const exact = db.$sql.from("notes").select((t) => ({ id: t.notes.id }));

    const loose = db.$sql
      .from("customers")
      .select((t) => ({ id: t.customers.id }));

    expect(await message(exact.union(loose))).toContain("different type");
  });

  it("reports mistakes as invalid_request results", async () => {
    const { $sql } = db;
    const customers = $sql.from("customers");

    expect(await message($sql.from("nothing" as never))).toContain(
      'Unknown table "nothing"',
    );
    expect(
      await message(customers.select((t) => ({ x: at(t.customers, "nope") }))),
    ).toContain('Unknown column "nope" on "customers"');
    expect(
      await message(customers.select((t) => ({ x: at(at(t, "b"), "id") }))),
    ).toContain('"b" is not in this query; it reads customers');
    expect(
      await message(
        customers.innerJoin("customers", (t) =>
          eq(t.customers.id, t.customers.id),
        ),
      ),
    ).toContain('{ as: "..." }');
    expect(await message(customers.limit(-1))).toContain("non-negative");
    expect(await message(customers.limit("1; --" as never))).toContain(
      "non-negative",
    );
    expect(await message(customers.select(() => ({})))).toContain(
      "at least one column",
    );
    expect(
      await message(
        customers.select((t) => ({ ["é".repeat(32)]: t.customers.id })),
      ),
    ).toContain("63 bytes");
    expect(
      await message(
        customers.select((t) => ({ total: sum(t.customers.name) })),
      ),
    ).toContain("sum() needs a numeric value; this is text");
    expect(await message(customers.orderBy(() => "id" as never))).toContain(
      "asc(...) or desc(...)",
    );
    expect(
      await message(
        customers
          .select((t) => ({ id: t.customers.id }))
          .orderBy((_t, output) => asc(at(output, "other"))),
      ),
    ).toContain('returns no "other"');

    let stray: Parameters<typeof eq<string>>[0] | undefined;
    await customers
      .where((t) => {
        stray = t.customers.name;

        return eq(t.customers.name, "x");
      })
      .toSql();

    expect(
      await message($sql.from("notes").where(() => eq(stray!, "x"))),
    ).toContain("belongs to another query");

    expect(() => $sql.with("customers" as never, customers)).toThrow(
      "the name of a table",
    );
  });
});

describe("results", () => {
  it("decodes codecs, aggregates and nulls", async () => {
    const { database } = plainDatabase((text) =>
      text.includes("row_to_json")
        ? [{ row: { id: 42, sum: "9007199254740993", low: null, n: 3 } }]
        : [],
    );

    const rows = await database
      .as(claims)
      .$sql.from("notes")
      .select((t) => ({
        id: t.notes.id,
        sum: sum(t.notes.id),
        low: min(t.notes.id),
        mean: avg(t.notes.id),
        n: count(),
      }))
      .all()
      .orThrow();

    expect(rows).toEqual([
      { id: "42", sum: "9007199254740993", low: null, n: 3 },
    ]);
  });

  it("fails a count a number can't hold", async () => {
    const { database } = plainDatabase((text) =>
      text.includes("row_to_json") ? [{ row: { n: 2 ** 53 } }] : [],
    );

    const result = await database
      .as(claims)
      .$sql.from("customers")
      .select(() => ({ n: count() }))
      .all();

    expect(result.error?.kind).toBe("invalid_value");
  });

  it("reads one row with first()", async () => {
    const { database, fake } = plainDatabase();
    const query = database.as(claims).$sql.from("customers").limit(5);

    expect(await query.first().orThrow()).toBeNull();
    expect(statements(fake.log)[0]).toContain("limit 1)");
  });

  it("maps errors with the definition's mapError", async () => {
    class Refused extends Error {}

    const fake = fakePgPool((text) => {
      if (text.includes("customers")) {
        throw Object.assign(new Error("no"), { code: "42501" });
      }

      return [];
    });

    const db = createDatabase(
      createSupabase(schema).mapError(() => new Refused()),
      { postgres: createPostgres({ pool: fake.pool }) },
    ).as(claims);

    const query = db.$sql.from("customers");

    expect((await query.all()).error?.kind).toBe("forbidden");
    await expect(query.all().orThrow()).rejects.toBeInstanceOf(Refused);
    await expect(query.stream().next()).rejects.toBeInstanceOf(Refused);
  });
});

describe("writes", () => {
  it("needs a where or allowAll()", async () => {
    // SAFETY: the types have no run() here; JavaScript does.
    const update = db.$sql
      .update("customers")
      .set({ name: "x" }) as unknown as ReturnType<
      ReturnType<
        ReturnType<typeof db.$sql.update<"customers">>["set"]
      >["allowAll"]
    >;

    const remove = db.$sql.delete("customers") as unknown as typeof update;

    expect((await update.run()).error?.message).toContain("allowAll()");
    expect((await remove.run()).error?.message).toContain("allowAll()");
    // A filter without a condition is no filter.
    expect(
      await message(
        (
          db.$sql.delete("customers", {
            where: { name: undefined },
          }) as unknown as typeof update
        ).maxAffected(1),
      ),
    ).toContain("allowAll()");
    expect((await db.$sql.delete("customers").allowAll().toSql()).ok).toBe(
      true,
    );
  });

  it("writes values as parameters and json as text", async () => {
    const { text, params } = await db.$sql
      .insert("customers")
      .values([
        { organizationId: "o", name: "A", metadata: { tier: "pro" } },
        { organizationId: "o", name: sql<string>`upper(${"b"}::text)` },
      ])
      .onConflict(["id"])
      .toSql()
      .orThrow();

    expect(text).toBe(
      'with m as (insert into "public"."customers" as t0 ("organization_id", "name", "metadata")' +
        " values ($1, $2, $3), ($4, upper($5::text), default)" +
        ' on conflict ("id") do update set "organization_id" = excluded."organization_id", "name" = excluded."name", "metadata" = excluded."metadata"' +
        ' where t0."organization_id" = excluded."organization_id" returning 1)' +
        " select count(*)::bigint as count from m",
    );
    expect(params).toEqual(["o", "A", '{"tier":"pro"}', "o", "b"]);
  });

  it("computes an update from the row and returns picked columns", async () => {
    const { text, params } = await db.$sql
      .update("notes")
      .set((t) => ({
        body: sql`${t.notes.body} || ${"!"}::text`,
        customerId: scalar(
          db.$sql
            .from("customers")
            .select((c) => ({ id: c.customers.id }))
            .limit(1),
        ) as never,
      }))
      .where((t) => eq(t.notes.id, "7"))
      .maxAffected(1)
      .returning((t) => ({ id: t.notes.id }))
      .toSql()
      .orThrow();

    expect(text).toBe(
      'with m as (update "public"."notes" as t0 set "body" = t0."body" || $1::text,' +
        ' "customer_id" = (select t1."id" as "id" from "public"."customers" as t1 limit 1)' +
        ' where t0."id" = $2 returning (select row_to_json(r) from (select t0."id"::text as "id") as r) as "row"),' +
        " c as (select case when count(*) > 1 then ('better_supabase:max_affected:' || count(*))::bigint else count(*)::bigint end as n from m)" +
        " select m.row from m cross join c where c.n >= 0",
    );
    expect(params).toEqual(["!", "7"]);
  });

  it("refuses columns nobody can write and unknown ones", async () => {
    const insert = (values: object) =>
      message(db.$sql.insert("notes").values(values as never));

    expect(await insert({ id: "1" })).toContain("read-only");
    expect(await insert({ nope: "1" })).toContain('Unknown column "nope"');
    expect(await insert([])).toContain("has no rows");
    expect(
      await message(
        db.$sql
          .update("notes")
          .set({ body: undefined } as never)
          .allowAll(),
      ),
    ).toContain("sets no columns");
  });

  it("refuses more parameters than the protocol carries", async () => {
    const values = Array.from({ length: 33_000 }, () => ({
      organizationId: "o",
      name: "x",
    }));

    expect(await message(db.$sql.insert("customers").values(values))).toContain(
      "65535",
    );
  });

  it("tells listeners about the write and its keys", async () => {
    const { definition, database } = plainDatabase((text) =>
      text.includes("count(*)") ? [{ count: "1" }] : [],
    );

    const seen: unknown[] = [];

    definition.events.on("mutation", ({ table, kind, keys }) => {
      seen.push({ table, kind, keys });
    });
    definition.events.on("query", ({ table, operation, ok }) => {
      seen.push({ table, operation, ok });
    });

    await database
      .as(claims)
      .$sql.update("customers")
      .set({ name: "x" })
      .where((t) => and(eq(t.customers.id, "c1"), sql<boolean>`true`))
      .run()
      .orThrow();

    expect(seen).toEqual([
      { table: "customers", operation: "update", ok: true },
      { table: "customers", kind: "update", keys: [{ id: "c1" }] },
    ]);
  });

  it("matches the list filter of a source's where option", async () => {
    const { text, params } = await db.$sql
      .from("customers", {
        where: { name: { startsWith: "A" }, notes: { some: { kind: "call" } } },
      })
      .select((t) => ({ id: t.customers.id }))
      .where((t) => isIn(t.customers.status, ["active", "lead"]))
      .toSql()
      .orThrow();

    expect(text).toContain('t0."name" like $1');
    expect(text).toContain('exists (select 1 from "public"."notes" as t1');
    expect(params).toEqual(["A%", "call", ["active", "lead"]]);
  });
});
