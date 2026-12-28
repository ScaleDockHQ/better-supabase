import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expectTypeOf, it } from "vitest";

import type { AsyncResult, Result } from "../../src/core/result.ts";
import type { BetterPostgres } from "../../src/postgres/pool.ts";
import type { Models } from "../fixtures/generated-camel.ts";

import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import {
  avg,
  coalesce,
  count,
  createDatabase,
  eq,
  gt,
  isIn,
  max,
  min,
  scalar,
  sql,
  sum,
} from "../../src/database/index.ts";
import { schema } from "../fixtures/generated-camel.ts";

declare const postgres: BetterPostgres;
declare const client: SupabaseClient;

const database = createDatabase(createSupabase(schema), { postgres });
const db = database.as({ sub: "u" });
const { $sql } = db;

describe("the bound db", () => {
  it("has none before a role is bound", () => {
    expectTypeOf(database).not.toHaveProperty("customers");
    expectTypeOf(database).not.toHaveProperty("$sql");
    expectTypeOf(database).not.toHaveProperty("$transaction");

    // @ts-expect-error -- no repository without a role.
    expectTypeOf(database.customers).toBeAny();
    // @ts-expect-error -- no SQL without a role.
    expectTypeOf(database.$sql).toBeAny();
  });

  it("has `$sql` and `$transaction` over Postgres, in a transaction too", async () => {
    expectTypeOf(db.customers).toHaveProperty("list");
    expectTypeOf(database.asAnon().$sql).toEqualTypeOf($sql);
    expectTypeOf(database.asService().$sql).toEqualTypeOf($sql);
    expectTypeOf(db.$with({}).$sql).toEqualTypeOf($sql);

    const result = await db.$transaction(async (tx) => {
      expectTypeOf(tx).toEqualTypeOf(db);

      return tx.customers.list({ select: ["id"] });
    });

    expectTypeOf(result).toEqualTypeOf<Result<{ id: string }[]>>();
    expectTypeOf(db.$transaction(async () => 1)).toEqualTypeOf<
      AsyncResult<number>
    >();
    expectTypeOf(
      db.$transaction((tx) => tx.$sql.delete("notes").allowAll().run()),
    ).toEqualTypeOf<AsyncResult<{ count: number }>>();
  });

  it("has the repositories alone over PostgREST", () => {
    const rest = createDatabase(createSupabase(schema), {
      client: () => client,
    }).asAnon();

    expectTypeOf(rest.customers).toHaveProperty("list");
    expectTypeOf(rest.$client).toEqualTypeOf<SupabaseClient>();

    // @ts-expect-error -- PostgREST has no SQL.
    expectTypeOf(rest.$sql).toBeAny();
    // @ts-expect-error -- PostgREST has no transactions.
    expectTypeOf(rest.$transaction).toBeAny();
  });

  it("needs one transport", () => {
    // @ts-expect-error -- neither of them.
    createDatabase(createSupabase(schema), {});
    // @ts-expect-error -- both of them.
    createDatabase(createSupabase(schema), { client: () => client, postgres });
  });

  it("has no session options over PostgREST", () => {
    createDatabase(createSupabase(schema), {
      client: () => client,
      // @ts-expect-error -- PostgREST opens its own transactions.
    }).asAnon({ session: { readOnly: true } });
  });
});

describe("select", () => {
  it("returns the row of the table without select()", async () => {
    const rows = await $sql.from("customers").all().orThrow();

    expectTypeOf(rows).toEqualTypeOf<Models["customers"]["Row"][]>();
  });

  it("types columns, aliases, aggregates and fragments", async () => {
    const row = await $sql
      .from("notes", { as: "n" })
      .select((t) => ({
        id: t.n.id,
        kind: t.n.kind,
        n: count(),
        total: sum(t.n.id),
        mean: avg(t.n.id),
        low: min(t.n.createdAt),
        extra: sql<boolean>`true`,
      }))
      .first()
      .orThrow();

    expectTypeOf(row).toEqualTypeOf<{
      id: string;
      kind: "call" | "meeting" | "email";
      n: number;
      total: string | null;
      mean: number | null;
      low: string | null;
      extra: boolean;
    } | null>();
  });

  it("sums numbers to numbers", () => {
    $sql.from("plans").select((t) => {
      expectTypeOf(sum(t.plans.position)).toEqualTypeOf(sql<number | null>`1`);

      return { position: t.plans.position };
    });
  });

  it("makes a left-joined table nullable, and an inner-joined one not", async () => {
    const rows = await $sql
      .from("customers")
      .innerJoin("organizations", (t) =>
        eq(t.organizations.id, t.customers.organizationId),
      )
      .leftJoin("notes", (t) => {
        // In its own condition the row is there.
        expectTypeOf(t.notes.body).toEqualTypeOf(sql<string>`1`);

        return eq(t.notes.customerId, t.customers.id);
      })
      .select((t) => ({
        organization: t.organizations.name,
        body: t.notes.body,
        known: coalesce(t.notes.body, ""),
        last: max(t.notes.id),
      }))
      .all()
      .orThrow();

    expectTypeOf(rows).toEqualTypeOf<
      {
        organization: string;
        body: string | null;
        known: string;
        last: string | null;
      }[]
    >();
  });

  it("checks names and operands", () => {
    // @ts-expect-error -- no such table.
    $sql.from("nothing");
    // @ts-expect-error -- no such column.
    $sql.from("customers").select((t) => ({ x: t.customers.nope }));
    // @ts-expect-error -- not in the query.
    $sql.from("customers").select((t) => ({ x: t.notes.id }));
    // @ts-expect-error -- not one of the statuses.
    $sql.from("customers").where((t) => eq(t.customers.status, "gone"));
    // @ts-expect-error -- null never equals; isNull() asks.
    $sql.from("customers").where((t) => eq(t.customers.kvk, null));
    // @ts-expect-error -- a string is no number.
    $sql.from("plans").where((t) => gt(t.plans.position, "1"));
    // @ts-expect-error -- a column is no condition.
    $sql.from("customers").where((t) => t.customers.name);
    // @ts-expect-error -- the query returns no such column.
    $sql.from("customers").orderBy((_t, output) => ({ by: output.nope }));

    const positions = $sql
      .from("plans")
      .select((p) => ({ x: p.plans.position }));

    // @ts-expect-error -- the subquery returns another type.
    $sql.from("customers").where((t) => isIn(t.customers.name, positions));
  });

  it("types with queries, scalars and set operations", async () => {
    const totals = $sql
      .from("notes")
      .select((t) => ({ customerId: t.notes.customerId, n: count() }))
      .groupBy((t) => t.notes.customerId);

    const builder = $sql.with("totals", totals);

    const rows = await builder
      .from("customers")
      .leftJoin("totals", (t) => eq(t.totals.customerId, t.customers.id))
      .select((t) => ({
        n: t.totals.n,
        plan: scalar(
          $sql.from("plans").select((p) => ({ position: p.plans.position })),
        ),
      }))
      .all()
      .orThrow();

    expectTypeOf(rows).toEqualTypeOf<
      { n: number | null; plan: number | null }[]
    >();

    // @ts-expect-error -- its filters belong in the query itself.
    builder.from("totals", { where: { n: 1 } });
    // @ts-expect-error -- the name belongs to the builder `with` returned.
    $sql.from("totals");

    const names = $sql
      .from("customers")
      .select((t) => ({ name: t.customers.name }));

    expectTypeOf(
      names
        .union($sql.from("tags").select((t) => ({ name: t.tags.name })))
        .orderBy((output) => ({ by: output.name, direction: "asc" }))
        .all(),
    ).toEqualTypeOf<AsyncResult<{ name: string }[]>>();

    // @ts-expect-error -- other columns.
    names.union($sql.from("tags").select((t) => ({ id: t.tags.id })));
  });

  it("types streams", async () => {
    for await (const row of $sql
      .from("customers")
      .select((t) => ({ id: t.customers.id }))
      .stream({ batchSize: 10 })) {
      expectTypeOf(row).toEqualTypeOf<{ id: string }>();
    }
  });
});

describe("plugin options", () => {
  const scoped = createDatabase(
    createSupabase(schema).use(trashExtension()).use(membershipsExtension()),
    { postgres },
  ).as({ sub: "u" }).$sql;

  it("are those of the table", () => {
    scoped.from("customers", { withDeleted: true, allTenants: true });
    scoped.delete("customers", { hard: true });
    scoped
      .from("organizations")
      .innerJoin(
        "customers",
        (t) => eq(t.customers.organizationId, t.organizations.id),
        { onlyDeleted: true },
      );

    // @ts-expect-error -- plans has no trash.
    scoped.from("plans", { withDeleted: true });
    // @ts-expect-error -- the plugin is not installed.
    $sql.from("customers", { withDeleted: true });
  });
});

describe("writes", () => {
  it("can't run without a where or allowAll()", () => {
    // @ts-expect-error -- every row.
    $sql.update("customers").set({ name: "x" }).run();
    // @ts-expect-error -- every row.
    $sql.delete("customers").run();
    // @ts-expect-error -- every row.
    $sql.delete("customers").returning();
  });

  it("types values and returned rows", async () => {
    // @ts-expect-error -- name is required.
    $sql.insert("customers").values({ organizationId: "o" });
    // @ts-expect-error -- no such status.
    $sql.update("customers").set({ status: "gone" });
    $sql.update("customers").set((t) => ({ name: t.customers.name }));

    const rows = await $sql
      .insert("customers")
      .values({ organizationId: "o", name: sql<string>`'x'` })
      .returning()
      .all()
      .orThrow();

    expectTypeOf(rows).toEqualTypeOf<Models["customers"]["Row"][]>();

    const id = await $sql
      .update("notes")
      .set({ body: "x" })
      .where((t) => eq(t.notes.id, "1"))
      .returning((t) => ({ id: t.notes.id }))
      .first()
      .orThrow();

    expectTypeOf(id).toEqualTypeOf<{ id: string } | null>();
  });
});
