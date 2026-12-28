import { describe, expect, it } from "vitest";

import { dbError } from "../../src/core/errors.ts";
import { err } from "../../src/core/result.ts";
import {
  and,
  asc,
  avg,
  coalesce,
  count,
  countDistinct,
  desc,
  eq,
  exists,
  gte,
  identifier,
  ilike,
  isIn,
  isNotIn,
  isNotNull,
  isNull,
  lt,
  lte,
  not,
  notExists,
  or,
  scalar,
  sql,
} from "../../src/database/index.ts";
import {
  claims,
  plainDatabase,
  scopedDatabase,
  statements,
  TENANT,
} from "./databases.ts";

const db = plainDatabase().database.as(claims);
const customers = db.$sql.from("customers");

const ids = db.$sql.from("customers").select((t) => ({ id: t.customers.id }));

/** Reads a name the types don't know, as JavaScript can. */
const at = (value: object, name: string): never =>
  (value as Record<string, never>)[name]!;

interface Compiled {
  toSql(): PromiseLike<{ readonly error: { message: string } | null }>;
}

const message = async (query: Compiled): Promise<string | undefined> =>
  (await query.toSql()).error?.message;

type Where = Parameters<typeof customers.where>[0];

/** The filter of a query on `customers` and its parameters. */
async function filter(
  pick: Where,
): Promise<{ readonly where: string; readonly params: readonly unknown[] }> {
  const { text, params } = await customers
    .select((t) => ({ id: t.customers.id }))
    .where(pick)
    .toSql()
    .orThrow();

  return { where: / where (.*)\) as r$/.exec(text)?.[1] ?? "", params };
}

describe("operators", () => {
  it.each<[string, Where, string, readonly unknown[]]>([
    [
      "gte and lte",
      (t) => and(gte(t.customers.name, "a"), lte(t.customers.name, "b")),
      '(t0."name" >= $1 and t0."name" <= $2)',
      ["a", "b"],
    ],
    ["lt", (t) => lt(t.customers.name, "b"), 't0."name" < $1', ["b"]],
    [
      "ilike",
      (t) => ilike(t.customers.name, "a%"),
      't0."name" ilike $1',
      ["a%"],
    ],
    ["isNull", (t) => isNull(t.customers.name), 't0."name" is null', []],
    [
      "isNotNull",
      (t) => isNotNull(t.customers.name),
      '(t0."name" is not null)',
      [],
    ],
    [
      "or and not",
      (t) => not(or(eq(t.customers.name, "a"), isNull(t.customers.name))),
      '(not ((t0."name" = $1) or (t0."name" is null)))',
      ["a"],
    ],
    [
      "isNotIn with a list",
      (t) => isNotIn(t.customers.name, ["a", "b"]),
      '(t0."name" <> all($1))',
      [["a", "b"]],
    ],
  ])("renders %s", async (_name, pick, where, params) => {
    expect(await filter(pick)).toEqual({ where, params });
  });

  it("reads a list and an absence from another query", async () => {
    const inside = await filter((t) => isIn(t.customers.id, ids));

    expect(inside.where).toBe(
      '(t0."id" in (select t1."id" as "id" from "public"."customers" as t1))',
    );

    const outside = await filter((t) => isNotIn(t.customers.id, ids));

    expect(outside.where).toBe(
      '(not (t0."id" in (select t1."id" as "id" from "public"."customers" as t1)))',
    );
    expect((await filter(() => notExists(ids))).where).toMatch(
      /^\(not exists \(select /,
    );
  });

  it("counts different values, falls back and names a column", async () => {
    const { text, params } = await customers
      .select((t) => ({
        names: countDistinct(t.customers.name),
        name: coalesce(t.customers.name, "none"),
        tier: sql<string>`${identifier('ti"er')}`,
        mean: avg(sql<number>`1`),
      }))
      .orderBy((t) => asc(t.customers.name, { nulls: "first" }))
      .distinct()
      .toSql()
      .orThrow();

    expect(text).toContain('select distinct count(distinct t0."name")');
    expect(text).toContain('coalesce(t0."name", $1) as "name"');
    expect(text).toContain('"ti""er" as "tier"');
    expect(text).toContain('avg(1) as "mean"');
    expect(text).toContain('order by t0."name" asc nulls first');
    expect(params).toEqual(["none"]);
  });

  it("groups by several columns", async () => {
    const { text } = await customers
      .select((t) => ({ name: t.customers.name, n: count() }))
      .groupBy((t) => [t.customers.name, t.customers.status])
      .toSql()
      .orThrow();

    expect(text).toContain('group by t0."name", t0."status"');
  });

  it("refuses what isn't a condition, a list, a name or a tagged template", async () => {
    expect(await message(customers.where(() => and()))).toContain(
      "and() needs at least one condition",
    );
    expect(await message(customers.where(() => or(true as never)))).toContain(
      "or() got boolean",
    );
    expect(await message(customers.where(() => true as never))).toContain(
      "where() needs a condition",
    );
    expect(
      await message(customers.where((t) => isIn(t.customers.id, "a" as never))),
    ).toContain("isIn() needs an array or a query");
    expect(
      await message(
        customers.where((t) => isNotIn(t.customers.id, [null] as never)),
      ),
    ).toContain("use isNull()");
    expect(await message(customers.where(() => exists({} as never)))).toContain(
      "$sql.from()",
    );
    expect(await message(customers.select(() => null as never))).toContain(
      "select() needs an object",
    );
    expect(
      await message(customers.select(() => ({ id: "id" }) as never)),
    ).toContain('"id" is not a column');
    expect(await message(customers.groupBy(() => "id" as never))).toContain(
      "groupBy() needs columns",
    );
    expect(() => identifier("")).toThrow("identifier() needs a name");
    expect(() => sql("select 1" as never)).toThrow("template tag");
    expect(() => sql`select ${undefined}`).toThrow("got undefined");
    expect(() => sql`select $1`).toThrow("numbers its parameters itself");
  });

  it("keeps the first mistake of a query", async () => {
    const wrong = customers
      .where(() => true as never)
      .select(() => null as never);

    expect(await message(wrong)).toContain("where() needs a condition");
  });
});

describe("queries of queries", () => {
  it("renders intersect and except", async () => {
    const { text } = await ids.intersect(ids).toSql().orThrow();

    expect(text).toContain(") intersect (");

    const rest = await ids.except(ids).limit(3).offset(1).toSql().orThrow();

    expect(rest.text).toContain(") except (");
    expect(rest.text).toContain(" limit 3 offset 1");
    expect(await message(ids.union({} as never))).toContain(
      "union() needs a query",
    );
  });

  it("reads the columns of a named set operation", async () => {
    const { text } = await db.$sql
      .with("everyone", ids.union(ids))
      .from("everyone")
      .select((t) => ({ ...t.everyone }))
      .where((t) => eq(t.everyone.id, "c1"))
      .toSql()
      .orThrow();

    expect(text).toContain("from w0 as t");
    expect(text).toContain('"id" = $1');
  });

  it("refuses an unknown column, options and a taken name for a with query", async () => {
    const named = db.$sql.with("active", ids);

    expect(
      await message(
        named.from("active").select((t) => ({ name: at(t.active, "name") })),
      ),
    ).toContain('"active" returns no column "name"');
    expect(
      await message(named.from("active", { where: { id: "1" } } as never)),
    ).toContain("its filters belong in that query");
    expect(() => named.with("active" as never, ids)).toThrow(
      "another with() query",
    );
    expect(() => db.$sql.with("bad", {} as never)).toThrow("$sql.from()");
    expect(await message(db.$sql.from("customers", { as: "" }))).toContain(
      "can't name a table",
    );
    expect(await message(db.$sql.from("customers", { as: "then" }))).toContain(
      "can't name a table",
    );
  });

  it("reports a mistake inside a subquery", async () => {
    const wrong = db.$sql.from("customers").where(() => true as never);

    expect(await message(customers.where(() => exists(wrong)))).toContain(
      "where() needs a condition",
    );
    expect(
      await message(
        customers.select(() => ({
          x: scalar(
            db.$sql
              .from("customers")
              .select((t) => ({
                id: t.customers.id,
                name: t.customers.name,
              })) as never,
          ),
        })),
      ),
    ).toContain("selects one column");
  });
});

describe("writes", () => {
  it("skips a taken key and returns the readable row", async () => {
    const { text } = await db.$sql
      .insert("customers")
      .values({ organizationId: "o", name: "A" })
      .onConflict(["id"], "ignore")
      .returning()
      .toSql()
      .orThrow();

    expect(text).toContain('on conflict ("id") do nothing returning ');
    expect(
      await message(
        db.$sql
          .insert("customers")
          .values({ organizationId: "o", name: "A" })
          .onConflict([] as never),
      ),
    ).toContain("the columns of a unique key");
  });

  it("deletes with a filter and returns the first row or null", async () => {
    const { database, fake } = plainDatabase((text) =>
      text.includes("delete from") ? [{ row: { id: "c1" } }] : [],
    );

    const removed = database
      .as(claims)
      .$sql.delete("customers")
      .where((t) => eq(t.customers.id, "c1"))
      .returning((t) => ({ id: t.customers.id }));

    expect(await removed.first().orThrow()).toEqual({ id: "c1" });
    expect(statements(fake.log)[0]).toContain(
      'delete from "public"."customers"',
    );

    const none = plainDatabase().database.as(claims);

    expect(
      await none.$sql
        .delete("customers")
        .where((t) => eq(t.customers.id, "c1"))
        .returning()
        .first()
        .orThrow(),
    ).toBeNull();
  });

  it("keeps the first mistake of a write", async () => {
    const wrong = db.$sql
      .delete("customers")
      .where(() => true as never)
      .maxAffected(1);

    expect(await message(wrong)).toContain("where() needs a condition");
  });

  it("refuses several rows without a column", async () => {
    expect(
      await message(db.$sql.insert("customers").values([{}, {}] as never)),
    ).toContain("several rows without columns");
  });
});

describe("raw", () => {
  it("runs a fragment and returns the driver's rows", async () => {
    const { database } = plainDatabase((text) =>
      text.startsWith("select ") && text.includes("as n") ? [{ n: 1 }] : [],
    );

    const { $sql } = database.as(claims);
    const one = $sql.raw(sql<{ n: number }>`select ${1}::int as n`);

    expect(await one.first().orThrow()).toEqual({ n: 1 });
    expect(await one.all().orThrow()).toEqual([{ n: 1 }]);
    expect(await one.toSql().orThrow()).toEqual({
      text: "select $1::int as n",
      params: [1],
    });
    expect(
      await $sql
        .raw(sql`select 2`)
        .first()
        .orThrow(),
    ).toBeNull();
  });

  it("needs a fragment, and { unscoped } next to a plugin that filters", async () => {
    expect(await message(db.$sql.raw("select 1" as never))).toContain(
      "raw() needs a sql`...` fragment",
    );

    const tenant = scopedDatabase().database.as(claims, { tenant: TENANT });
    const all = sql`select 1`;

    expect(await message(tenant.$sql.raw(all))).toContain("unscoped: true");
    expect(
      await message(tenant.$sql.raw(all, { unscoped: true })),
    ).toBeUndefined();
  });
});

describe("streams and transactions", () => {
  it("stops a stream at the row after an abort", async () => {
    const controller = new AbortController();

    const { database, fake } = plainDatabase((text) =>
      text.startsWith("fetch") ? [{ row: { n: 1 } }, { row: { n: 2 } }] : [],
    );

    const seen: unknown[] = [];

    const read = async (): Promise<void> => {
      for await (const row of database
        .as(claims)
        .$sql.from("customers")
        .select(() => ({ n: sql<number>`1` }))
        .stream({ batchSize: 2, signal: controller.signal })) {
        seen.push(row);
        controller.abort();
      }
    };

    await expect(read()).rejects.toMatchObject({ error: { kind: "aborted" } });
    expect(seen).toEqual([{ n: 1 }]);
    expect(fake.log.some((text) => text.startsWith("close"))).toBe(true);
    expect(fake.released).toBe(1);
  });

  it("streams on the connection of its transaction", async () => {
    const { database, fake } = plainDatabase();

    await database
      .as(claims)
      .$transaction(async (tx) => {
        const seen: unknown[] = [];

        for await (const row of tx.$sql.from("customers").stream()) {
          seen.push(row);
        }

        expect(seen).toEqual([]);
      })
      .orThrow();

    expect(fake.connections).toBe(1);
    expect(fake.log.filter((text) => text === "commit")).toHaveLength(1);
  });

  it("keeps the outer transaction when a nested one returns a failure", async () => {
    const { database, fake } = plainDatabase();
    const error = dbError("conflict", "taken");

    const result = await database.as(claims).$transaction(async (tx) => {
      const inner = await tx.$transaction(async () => err(error));

      await tx.$sql.from("customers").all().orThrow();

      return inner.ok;
    });

    expect(result).toMatchObject({ ok: true, data: false });
    expect(fake.log.some((text) => text.startsWith("rollback to"))).toBe(true);
    expect(fake.log.at(-1)).toBe("commit");
  });

  it("refuses the outer client while a nested transaction runs, and a client after its end", async () => {
    const { database } = plainDatabase();
    let kept: ReturnType<typeof database.as> | undefined;
    let during: string | undefined;

    await database.as(claims).$transaction(async (tx) => {
      kept = tx as typeof kept;

      await tx.$transaction(async () => {
        during = (await tx.$sql.from("customers").all()).error?.message;
      });
    });

    expect(during).toContain("A nested transaction is open");
    expect(
      (await kept?.$sql.from("customers").all())?.error?.message,
    ).toContain("This transaction has ended");
  });

  it("fails a transaction whose callback caught a failed statement", async () => {
    const { database, fake } = plainDatabase((text) => {
      if (text.includes("customers")) {
        throw Object.assign(new Error("no"), { code: "42501" });
      }

      return [];
    });

    const result = await database.as(claims).$transaction(async (tx) => {
      await tx.$sql
        .from("customers")
        .orderBy((t) => desc(t.customers.name))
        .all();

      return "done";
    });

    expect(result.error?.kind).toBe("forbidden");
    expect(fake.log.at(-1)).toBe("rollback");
  });
});
