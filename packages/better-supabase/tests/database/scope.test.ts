import { describe, expect, it } from "vitest";

import type { Models } from "../fixtures/generated-camel.ts";

import { createSupabase } from "../../src/core/define.ts";
import { definePlugin } from "../../src/core/plugin.ts";
import { providerReads } from "../../src/core/provider-reads.ts";
import {
  and,
  asc,
  count,
  createDatabase,
  eq,
  exists,
  isIn,
  scalar,
  sql,
} from "../../src/database/index.ts";
import { guards, strictGuards } from "../../src/lint/guards.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { fakePgPool } from "../fixtures/fake-pg-pool.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { TENANT, USER, claims, scopedDatabase } from "./databases.ts";

const { database } = scopedDatabase();
const db = database.as(claims);
const { $sql } = db;

/** How many filters on a tenant column the statement has. */
const tenants = (text: string): number =>
  text.match(/"organization_id" = \$\d+/g)?.length ?? 0;

const textOf = async (query: {
  toSql(): { orThrow(): Promise<{ text: string; params: readonly unknown[] }> };
}) => query.toSql().orThrow();

describe("tenant and trash scoping", () => {
  it("covers the table, its joins, subqueries, with queries and set operations", async () => {
    const { text, params } = await textOf(
      $sql
        .with("open", $sql.from("projects"))
        .from("customers")
        .innerJoin("notes", (t) => eq(t.notes.customerId, t.customers.id))
        .leftJoin("open", (t) =>
          eq(t.open.organizationId, t.customers.organizationId),
        )
        .select((t) => ({
          name: t.customers.name,
          contacts: scalar(
            $sql.from("contacts").select(() => ({ n: count() })),
          ),
        }))
        .where((t) =>
          and(
            exists(
              $sql
                .from("locations")
                .where((l) => eq(l.locations.customerId, t.customers.id)),
            ),
            isIn(
              t.customers.id,
              $sql.from("tasks").select((k) => ({ id: k.tasks.id })),
            ),
          ),
        )
        .union(
          $sql
            .from("tags")
            .select((t) => ({
              name: t.tags.name,
              contacts: sql<number | null>`null::bigint`,
            })),
        ),
    );

    // customers, notes, projects, contacts, locations, tasks and tags.
    expect(tenants(text)).toBe(7);
    expect(params.filter((value) => value === TENANT)).toHaveLength(7);
    // customers.archivedAt and projects.deletedAt.
    expect(text.match(/is null/g)).toHaveLength(2);
  });

  it("puts the scope of a left-joined table in its on clause", async () => {
    const { text } = await textOf(
      $sql
        .from("organizations")
        .leftJoin("customers", (t) =>
          eq(t.customers.organizationId, t.organizations.id),
        )
        .select((t) => ({ name: t.customers.name })),
    );

    expect(text).toContain(
      'on (t1."organization_id" = t0."id") and (t1."archived_at" is null and t1."organization_id" = $1)',
    );
    expect(text).not.toContain("where");
  });

  it("lifts it per table", async () => {
    const { text } = await textOf(
      $sql
        .from("customers", { allTenants: true, withDeleted: true })
        .innerJoin("notes", (t) => eq(t.notes.customerId, t.customers.id)),
    );

    expect(tenants(text)).toBe(1);
    expect(text).not.toContain("is null");

    const all = await textOf(db.$withoutPlugins().$sql.from("customers"));

    expect(tenants(all.text)).toBe(0);
  });

  it("covers the writes and the tables inside them", async () => {
    const update = await textOf(
      $sql
        .update("customers")
        .set({ name: "x" })
        .where((t) =>
          exists(
            $sql
              .from("notes")
              .where((n) => eq(n.notes.customerId, t.customers.id)),
          ),
        ),
    );

    expect(tenants(update.text)).toBe(2);

    const removed = await textOf($sql.delete("customers").allowAll());

    expect(removed.text).toContain('update "public"."customers"');
    expect(tenants(removed.text)).toBe(1);

    const hard = await textOf(
      $sql.delete("customers", { hard: true }).allowAll(),
    );

    expect(hard.text).toContain('delete from "public"."customers"');
    expect(tenants(hard.text)).toBe(1);
  });

  it("fills the tenant of an insert and refuses another, or an expression", async () => {
    const filled = await textOf(
      $sql.insert("customers").values({ name: "x" } as never),
    );

    expect(filled.params).toContain(TENANT);

    for (const organizationId of [
      "00000000-0000-4000-8000-000000000002",
      sql<string>`gen_random_uuid()`,
    ]) {
      const result = await $sql
        .insert("customers")
        .values({ organizationId, name: "x" })
        .toSql();

      expect(result.error?.kind).toBe("forbidden");
    }
  });

  it("fails without a tenant, as the repositories do", async () => {
    const nowhere = database.as({ sub: USER });

    expect((await nowhere.$sql.from("customers").toSql()).error?.kind).toBe(
      "forbidden",
    );
    expect((await nowhere.customers.list()).error?.kind).toBe("forbidden");
    // A table without a tenant column needs none.
    expect((await nowhere.$sql.from("plans").toSql()).ok).toBe(true);
  });

  it("refuses a raw statement it can't scope, unless asked", async () => {
    const statement = sql`select * from public.customers`;
    const refused = await $sql.raw(statement).toSql();

    expect(refused.error).toMatchObject({ kind: "invalid_request" });
    expect(refused.error?.message).toContain('"softDelete", "tenant"');
    expect((await $sql.raw(statement, { unscoped: true }).toSql()).ok).toBe(
      true,
    );
    expect((await db.$withoutPlugins().$sql.raw(statement).toSql()).ok).toBe(
      true,
    );
  });

  it("scopes a builder query inside a raw statement", async () => {
    const { text } = await textOf(
      $sql.raw(sql`select * from (${$sql.from("customers")}) as c`, {
        unscoped: true,
      }),
    );

    expect(tenants(text)).toBe(1);
  });
});

/** A db with one plugin after the schema's own. */
function withPlugin(
  plugin: Parameters<
    ReturnType<typeof createSupabase<Models, unknown, never>>["use"]
  >[0],
  meta = schema,
) {
  return createDatabase(createSupabase(meta).use(plugin), {
    postgres: createPostgres({ pool: fakePgPool().pool }),
  }).as(claims);
}

const sensitive = defineSchema<Models>({
  ...schema.meta,
  tables: {
    ...schema.meta.tables,
    customers: {
      ...schema.meta.tables["customers"]!,
      columns: {
        ...schema.meta.tables["customers"]!.columns,
        kvk: {
          ...schema.meta.tables["customers"]!.columns["kvk"]!,
          sensitive: true,
        },
      },
    },
  },
});

describe("guards", () => {
  const strict = createDatabase(
    createSupabase(sensitive).use(
      guards({ rules: strictGuards(), report: () => {} }),
    ),
    { postgres: createPostgres({ pool: fakePgPool().pool }) },
  ).as(claims).$sql;

  const refusal = async (query: {
    toSql(): PromiseLike<{ readonly error: { message: string } | null }>;
  }) => (await query.toSql()).error?.message.split(":")[0];

  const names = strict
    .from("customers")
    .select((t) => ({ name: t.customers.name }));

  it("check the page the caller gets", async () => {
    expect(await refusal(names)).toBe("noUnboundedList");
    expect(await refusal(names.limit(5))).toBe("requireOrderByForCursor");

    const page = names.orderBy((t) => asc(t.customers.name));

    expect(await refusal(page.limit(5000))).toBe("maxLimit");
    expect(await refusal(page.limit(5))).toBeUndefined();
    // The limit of a set operation covers its sides.
    expect(
      await refusal(
        names
          .union(names)
          .orderBy((output) => asc(output.name))
          .limit(5),
      ),
    ).toBeUndefined();
    expect(await refusal(names.union(names))).toBe("noUnboundedList");
  });

  it("leave aggregates and the tables inside a query alone", async () => {
    expect(
      await refusal(
        strict
          .from("customers")
          .select(() => ({ n: count() }))
          .where((t) =>
            isIn(
              t.customers.id,
              strict.from("notes").select((n) => ({ id: n.notes.customerId })),
            ),
          ),
      ),
    ).toBeUndefined();
  });

  it("find a sensitive column wherever the result reads it", async () => {
    const one = strict
      .from("customers")
      .orderBy((t) => asc(t.customers.name))
      .limit(1);

    expect(await refusal(one)).toBe("noSensitiveSelect");
    expect(
      await refusal(one.select((t) => ({ x: sql`upper(${t.customers.kvk})` }))),
    ).toBe("noSensitiveSelect");
    expect(
      await refusal(
        one.select((t) => ({
          x: scalar(
            strict.from("plans").select(() => ({ kvk: t.customers.kvk })),
          ),
        })),
      ),
    ).toBe("noSensitiveSelect");
    expect(
      await refusal(
        strict
          .from("plans")
          .orderBy((t) => asc(t.plans.key))
          .limit(1)
          .select(() => ({
            x: scalar(
              strict
                .from("customers")
                .select((c) => ({ kvk: c.customers.kvk })),
            ),
          })),
      ),
    ).toBe("noSensitiveSelect");
    expect(
      await refusal(
        strict
          .from("customers", { sensitive: true })
          .orderBy((t) => asc(t.customers.name))
          .limit(1),
      ),
    ).toBeUndefined();
  });

  it("see the key a write pins", async () => {
    const update = strict.update("customers").set({ name: "x" });

    expect(
      await refusal(update.where((t) => eq(t.customers.id, "c1"))),
    ).toBeUndefined();
    expect(await refusal(update.where((t) => eq(t.customers.name, "a")))).toBe(
      "requireMaxAffected",
    );
    expect(
      await refusal(
        update.where((t) => eq(t.customers.name, "a")).maxAffected(5),
      ),
    ).toBeUndefined();
  });
});

describe("other rewrites", () => {
  it("reads through a masked view", async () => {
    const masked = withPlugin(
      providerReads({
        fieldViews: {
          customers: { view: "masked.customers", fieldsColumn: "fields" },
        },
      }),
    );

    const { text } = await textOf(
      masked.$sql.from("customers").select((t) => ({ id: t.customers.id })),
    );

    expect(text).toContain('from "masked"."customers" as t0');
  });

  it("refuses a read that has to go through a function", async () => {
    const logged = withPlugin(
      providerReads({
        readLogged: {
          customers: { function: "read_customers", permission: "x" },
        },
      }),
    );

    const pinned = logged.$sql
      .from("customers")
      .where((t) => eq(t.customers.id, "c1"));

    expect((await pinned.toSql()).error).toMatchObject({
      kind: "invalid_request",
      table: "customers",
    });

    const joined = logged.$sql
      .from("organizations")
      .innerJoin("customers", (t) =>
        eq(t.customers.organizationId, t.organizations.id),
      );

    expect((await joined.toSql()).ok).toBe(false);
  });

  it("refuses a plugin that drops a column or caps the rows", async () => {
    const capped = withPlugin(
      definePlugin({
        name: "cap",
        transformQuery: (op) =>
          op.kind === "select" ? { ...op, limit: 1 } : op,
      }),
    );

    const dropped = withPlugin(
      definePlugin({
        name: "drop",
        transformQuery: (op) =>
          op.kind === "select"
            ? { ...op, selection: { columns: [], includes: [] } }
            : op,
      }),
    );

    for (const { $sql: builder } of [capped, dropped]) {
      expect(
        (await builder.from("customers").toSql()).error?.message,
      ).toContain("a plugin changed");
    }
  });

  it("names a plugin that throws", async () => {
    const broken = withPlugin(
      definePlugin({
        name: "broken",
        transformQuery: () => {
          throw new Error("boom");
        },
      }),
    );

    expect((await broken.$sql.from("customers").toSql()).error).toMatchObject({
      message: "boom",
      details: 'plugin "broken" transformQuery threw',
    });
  });

  it("awaits an async beforeMutation", async () => {
    const stamped = withPlugin(
      definePlugin({
        name: "stamp",
        beforeMutation: async (op) =>
          op.kind === "update"
            ? { ...op, set: { ...op.set, kvk: "stamped" } }
            : op,
      }),
    );

    const { params } = await textOf(
      stamped.$sql.update("customers").set({ name: "x" }).allowAll(),
    );

    expect(params).toEqual(["x", "stamped"]);
  });
});
