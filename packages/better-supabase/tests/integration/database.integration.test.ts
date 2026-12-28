import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { SqlBuilder } from "../../src/database/index.ts";
import type { Models } from "../fixtures/generated-camel.ts";

import { createdByExtension } from "../../src/blocks/created-by/index.ts";
import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { updatedAtExtension } from "../../src/blocks/updated-at/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { DbException, dbError } from "../../src/core/errors.ts";
import {
  and,
  asc,
  avg,
  coalesce,
  count,
  countDistinct,
  createDatabase,
  desc,
  eq,
  exists,
  gt,
  identifier,
  ilike,
  isIn,
  isNotIn,
  isNull,
  like,
  max,
  neq,
  notExists,
  or,
  scalar,
  sql,
  sum,
} from "../../src/database/index.ts";
import { createPostgres } from "../../src/postgres/index.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { stackDbUrl } from "./stack-env.ts";

const live = await (async () => {
  const probe = createPostgres({ connectionString: stackDbUrl(), max: 1 });

  try {
    await probe.admin.queryRaw("select 1");

    return true;
  } catch {
    return false;
  } finally {
    await probe.end();
  }
})();

const NORTH = "00000000-0000-4000-8000-0000000d0001";
const SOUTH = "00000000-0000-4000-8000-0000000d0002";
const ACME = "00000000-0000-4000-8000-000000000001";

/** The seeded owner of Acme; `beforeAll` makes the user a member of both. */
const USER = "00000000-0000-4000-8000-0000000000a1";

const customer = (index: number): string =>
  `00000000-0000-4000-8000-0000000d1${String(index).padStart(3, "0")}`;

const project = (index: number): string =>
  `00000000-0000-4000-8000-0000000d2${String(index).padStart(3, "0")}`;

const claimsOf = (tenant: string) => ({
  sub: USER,
  role: "authenticated",
  tenant_id: tenant,
});

/** What the connection of a pool looks like to the next one that takes it. */
const IDENTITY = `select current_user as "user",
  coalesce(current_setting('request.jwt.claims', true), '') as claims`;

/** Streams customers one at a time and breaks out when `enough` says so. */
async function leave(
  { $sql }: { readonly $sql: SqlBuilder<Models> },
  enough: () => boolean | Promise<boolean>,
): Promise<void> {
  for await (const row of $sql.from("customers").stream({ batchSize: 1 })) {
    expect(row).toHaveProperty("id");

    if (await enough()) {
      break;
    }
  }
}

describe.skipIf(!live)("role-bound database", () => {
  // One connection: whatever a role leaves on it, the next query sees.
  const postgres = createPostgres({ connectionString: stackDbUrl(), max: 1 });

  const plain = createDatabase(createSupabase(schema), { postgres });

  const scoped = createDatabase(
    createSupabase(schema)
      .use(trashExtension())
      .use(membershipsExtension())
      .use(updatedAtExtension())
      .use(createdByExtension()),
    { postgres },
  );

  const service = plain.asService();
  const north = plain.as(claimsOf(NORTH));
  const south = plain.as(claimsOf(SOUTH));
  const northScoped = scoped.as(claimsOf(NORTH));

  const identity = async () => {
    const [row] = await postgres.admin.queryRaw(IDENTITY);

    return row;
  };

  const clear = async (): Promise<void> => {
    await service.$sql
      .delete("organizations")
      .where((t) => isIn(t.organizations.id, [NORTH, SOUTH]))
      .run()
      .orThrow();
  };

  beforeAll(async () => {
    await clear();

    await service
      .$transaction(async (tx) => {
        await tx.$sql
          .insert("organizations")
          .values([
            { id: NORTH, name: "North", slug: "database-roles-north" },
            { id: SOUTH, name: "South", slug: "database-roles-south" },
          ])
          .run()
          .orThrow();

        await tx.$sql
          .insert("memberships")
          .values(
            [NORTH, SOUTH].map((organizationId) => ({
              organizationId,
              userId: USER,
              role: sql<string>`(select role from public.memberships where user_id = ${USER} and organization_id = ${ACME})`,
            })),
          )
          .run()
          .orThrow();

        await tx.$sql
          .insert("customers")
          .values([
            {
              id: customer(1),
              organizationId: NORTH,
              name: "Alder",
              status: "active",
              kvk: "1",
              metadata: { tier: "pro" },
            },
            {
              id: customer(2),
              organizationId: NORTH,
              name: "Birch",
              status: "active",
            },
            {
              id: customer(3),
              organizationId: NORTH,
              name: "Cedar",
              status: "lead",
            },
            {
              id: customer(4),
              organizationId: NORTH,
              name: "Dogwood",
              status: "lead",
              archivedAt: "2026-01-01T00:00:00Z",
            },
            { id: customer(5), organizationId: SOUTH, name: "Sorrel" },
          ])
          .run()
          .orThrow();

        await tx.$sql
          .insert("notes")
          .values([
            { organizationId: NORTH, customerId: customer(1), body: "first" },
            { organizationId: NORTH, customerId: customer(1), body: "second" },
            { organizationId: NORTH, customerId: customer(2), body: "third" },
            { organizationId: SOUTH, customerId: customer(5), body: "south" },
          ])
          .run()
          .orThrow();

        await tx.$sql
          .insert("projects")
          .values([
            {
              id: project(1),
              organizationId: NORTH,
              name: "Exact",
              budgetMinor: "9007199254740993",
            },
            {
              id: project(2),
              organizationId: NORTH,
              name: "Small",
              budgetMinor: "10",
            },
          ])
          .run()
          .orThrow();
      })
      .orThrow();
  });

  afterAll(async () => {
    await clear();
    await postgres.end();
  });

  describe("roles", () => {
    const names = (db: typeof north) =>
      db.$sql
        .from("customers")
        .select((t) => ({ name: t.customers.name }))
        .where((t) => isIn(t.customers.organizationId, [NORTH, SOUTH]))
        .orderBy((t) => asc(t.customers.name))
        .all()
        .orThrow();

    it("applies RLS to every query of a user", async () => {
      expect((await names(north)).map((row) => row.name)).toEqual([
        "Alder",
        "Birch",
        "Cedar",
        "Dogwood",
      ]);
      expect(await names(south)).toEqual([{ name: "Sorrel" }]);

      expect(
        (await south.customers.list({ select: ["name"] }).orThrow()).map(
          (row) => row.name,
        ),
      ).toEqual(["Sorrel"]);

      const raw = await south.$sql
        .raw<{ name: string }>(sql`select name from public.customers`)
        .all()
        .orThrow();

      expect(raw).toEqual([{ name: "Sorrel" }]);

      const streamed: string[] = [];

      for await (const row of south.$sql
        .from("customers")
        .select((t) => ({ name: t.customers.name }))
        .stream()) {
        streamed.push(row.name);
      }

      expect(streamed).toEqual(["Sorrel"]);

      const inside = await south.$transaction((tx) => names(tx)).orThrow();

      expect(inside).toEqual([{ name: "Sorrel" }]);
    });

    it("refuses what the visitor role may not read", async () => {
      const result = await plain.asAnon().$sql.from("customers").all();

      expect(result.error?.kind).toBe("forbidden");
    });

    it("lets only the service past RLS", async () => {
      expect(await names(service)).toHaveLength(5);
    });

    it("keeps a user from writing rows of another tenant", async () => {
      const foreign = await south.$sql
        .insert("customers")
        .values({ organizationId: NORTH, name: "Intruder" })
        .run();

      expect(foreign.error?.kind).toBe("forbidden");

      const updated = await south.$sql
        .update("customers")
        .set({ name: "Taken" })
        .where((t) => eq(t.customers.organizationId, NORTH))
        .run()
        .orThrow();

      expect(updated).toEqual({ count: 0 });

      const deleted = await south.$sql
        .delete("customers")
        .where((t) => eq(t.customers.id, customer(1)))
        .run()
        .orThrow();

      expect(deleted).toEqual({ count: 0 });
    });

    it("runs a policy-checked upsert without touching foreign rows", async () => {
      const result = await south.$sql
        .insert("customers")
        .values({ id: customer(1), organizationId: SOUTH, name: "Taken" })
        .onConflict(["id"])
        .run();

      expect(result.ok ? result.data.count : 0).toBe(0);
      expect((await names(service)).map((row) => row.name)).toContain("Alder");
    });
  });

  describe("the pooled connection", () => {
    it("carries no role or claims to the next query", async () => {
      const clean = await identity();

      expect(clean).toMatchObject({ claims: "" });

      const who = () =>
        north.$sql
          .raw<{ user: string }>(sql`select current_user as "user"`)
          .first()
          .orThrow();

      expect(await who()).toEqual({ user: "authenticated" });
      expect(await identity()).toEqual(clean);

      // A failed statement.
      await north.$sql.raw(sql`select 1 / 0`).all();

      expect(await identity()).toEqual(clean);

      // A stream left early, and one whose loop body throws.
      await leave(north, () => true);

      expect(await identity()).toEqual(clean);

      await expect(
        (async () => {
          await leave(north, () => {
            throw new Error("stop");
          });
        })(),
      ).rejects.toThrow("stop");
      expect(await identity()).toEqual(clean);

      // A transaction that throws, and one that commits.
      await north.$transaction(async () => {
        throw new Error("stop");
      });

      expect(await identity()).toEqual(clean);

      await north.$transaction((tx) => tx.$sql.from("notes").all());

      expect(await identity()).toEqual(clean);
    });

    it("refuses a statement sent after its transaction ended", async () => {
      let leaked: typeof north | undefined;

      await north
        .$transaction(async (tx) => {
          leaked = tx;
        })
        .orThrow();

      const late = await leaked!.$sql.from("customers").all();

      expect(late.error).toMatchObject({ kind: "invalid_request" });

      const repository = await leaked!.customers.list();

      expect(repository.error).toMatchObject({ kind: "invalid_request" });
    });
  });

  describe("queries", () => {
    it("returns the rows a repository returns", async () => {
      const [built, listed] = [
        await north.$sql
          .from("projects", { where: { organizationId: NORTH } })
          .orderBy((t) => asc(t.projects.name))
          .all()
          .orThrow(),
        await north.projects
          .list({ where: { organizationId: NORTH }, orderBy: { name: "asc" } })
          .orThrow(),
      ];

      expect(built).toEqual(listed);
      expect(built[0]?.budgetMinor).toBe("9007199254740993");
    });

    it("sorts an exact column by value, not by its text", async () => {
      const rows = await north.$sql
        .from("projects", { where: { organizationId: NORTH } })
        .select((t) => ({ budget: t.projects.budgetMinor }))
        .orderBy((_t, output) => asc(output.budget))
        .all()
        .orThrow();

      expect(rows).toEqual([{ budget: "10" }, { budget: "9007199254740993" }]);
    });

    it("joins, groups and sorts", async () => {
      const rows = await north.$sql
        .from("customers", { as: "c" })
        .leftJoin("notes", (t) => eq(t.notes.customerId, t.c.id))
        .select((t) => ({
          name: t.c.name,
          notes: count(t.notes.id),
          latest: max(t.notes.id),
        }))
        .where((t) => neq(t.c.status, "archived"))
        .groupBy((t) => [t.c.id, t.c.name])
        .having((t) => or(gt(count(t.notes.id), 0), like(t.c.name, "C%")))
        .orderBy((t, output) => [desc(output.notes), asc(t.c.name)])
        .all()
        .orThrow();

      expect(rows).toEqual([
        { name: "Alder", notes: 2, latest: expect.stringMatching(/^\d+$/) },
        { name: "Birch", notes: 1, latest: expect.stringMatching(/^\d+$/) },
        { name: "Cedar", notes: 0, latest: null },
      ]);
    });

    it("reads a table twice under two names", async () => {
      const rows = await north.$sql
        .from("customers")
        .innerJoin(
          "customers",
          (t) =>
            and(
              eq(t.other.status, t.customers.status),
              gt(t.other.name, t.customers.name),
            ),
          { as: "other" },
        )
        .select((t) => ({ left: t.customers.name, right: t.other.name }))
        .orderBy((_t, output) => asc(output.left))
        .all()
        .orThrow();

      expect(rows).toEqual([
        { left: "Alder", right: "Birch" },
        { left: "Cedar", right: "Dogwood" },
      ]);
    });

    it("aggregates with exact sums and plain averages", async () => {
      const row = await north.$sql
        .from("projects", { where: { organizationId: NORTH } })
        .select((t) => ({
          total: sum(t.projects.budgetMinor),
          mean: avg(t.projects.budgetMinor),
          currencies: countDistinct(t.projects.currency),
          rows: count(),
        }))
        .first()
        .orThrow();

      expect(row).toMatchObject({
        total: "9007199254741003",
        currencies: 1,
        rows: 2,
      });
      expect(typeof row?.mean).toBe("number");
    });

    it("returns one row for an aggregate whose filter can't match", async () => {
      const row = await north.$sql
        .from("customers")
        .select(() => ({ rows: count() }))
        .where((t) => isIn(t.customers.id, []))
        .first()
        .orThrow();

      expect(row).toEqual({ rows: 0 });
    });

    it("uses correlated subqueries", async () => {
      const { $sql } = north;

      const notesOf = (id: Parameters<typeof eq<string>>[0]) =>
        $sql.from("notes").where((n) => eq(n.notes.customerId, id));

      const rows = await $sql
        .from("customers")
        .select((t) => ({
          name: t.customers.name,
          first: scalar(
            notesOf(t.customers.id)
              .select((n) => ({ body: n.notes.body }))
              .orderBy((n) => asc(n.notes.id))
              .limit(1),
          ),
        }))
        .where((t) => exists(notesOf(t.customers.id)))
        .orderBy((t) => asc(t.customers.name))
        .all()
        .orThrow();

      expect(rows).toEqual([
        { name: "Alder", first: "first" },
        { name: "Birch", first: "third" },
      ]);

      const without = await $sql
        .from("customers")
        .select((t) => ({ name: t.customers.name }))
        .where((t) =>
          and(
            notExists(notesOf(t.customers.id)),
            isNotIn(
              t.customers.id,
              $sql.from("notes").select((n) => ({ id: n.notes.customerId })),
            ),
          ),
        )
        .orderBy((t) => asc(t.customers.name))
        .all()
        .orThrow();

      expect(without.map((row) => row.name)).toEqual(["Cedar", "Dogwood"]);
    });

    it("reads with queries and set operations", async () => {
      const perCustomer = north.$sql
        .from("notes")
        .select((t) => ({ customerId: t.notes.customerId, notes: count() }))
        .groupBy((t) => t.notes.customerId);

      const builder = north.$sql.with("busy", perCustomer);

      const rows = await builder
        .from("customers")
        .leftJoin("busy", (t) => eq(t.busy.customerId, t.customers.id))
        .select((t) => ({
          name: t.customers.name,
          notes: coalesce(t.busy.notes, 0),
        }))
        .orderBy((_t, output) => [desc(output.notes), asc(output.name)])
        .limit(2)
        .offset(1)
        .all()
        .orThrow();

      expect(rows).toEqual([
        { name: "Birch", notes: 1 },
        { name: "Cedar", notes: 0 },
      ]);

      const active = north.$sql
        .from("customers")
        .select((t) => ({ name: t.customers.name, id: t.customers.id }))
        .where((t) => eq(t.customers.status, "active"));

      const withA = north.$sql
        .from("customers")
        // The other order: the columns are matched by name.
        .select((t) => ({ id: t.customers.id, name: t.customers.name }))
        .where((t) => ilike(t.customers.name, "a%"));

      const picked = async (query: { all: typeof active.all }) =>
        (await query.all().orThrow()).map((row) => row.name).toSorted();

      expect(await picked(active.union(withA))).toEqual(["Alder", "Birch"]);
      expect(await picked(active.unionAll(withA))).toEqual([
        "Alder",
        "Alder",
        "Birch",
      ]);
      expect(await picked(active.intersect(withA))).toEqual(["Alder"]);
      expect(
        await picked(
          active
            .except(withA)
            .orderBy((output) => asc(output.name))
            .limit(5),
        ),
      ).toEqual(["Birch"]);
    });

    it("places nulls and drops duplicates", async () => {
      const kvks = await north.$sql
        .from("customers")
        .distinct()
        .select((t) => ({ kvk: t.customers.kvk }))
        .orderBy((_t, output) => asc(output.kvk, { nulls: "first" }))
        .all()
        .orThrow();

      expect(kvks).toEqual([{ kvk: null }, { kvk: "1" }]);
    });

    it("compares json by value", async () => {
      const rows = await north.$sql
        .from("customers")
        .select((t) => ({ name: t.customers.name, tier: t.customers.metadata }))
        .where((t) => eq(t.customers.metadata, { tier: "pro" }))
        .all()
        .orThrow();

      expect(rows).toEqual([{ name: "Alder", tier: { tier: "pro" } }]);
    });
  });

  describe("injection", () => {
    const attacks = [
      `'; drop table public.customers; --`,
      `" or 1=1 --`,
      `$1; select 1`,
      `\\'; reset role; --`,
      `') union select null --`,
    ];

    it("sends hostile values as parameters", async () => {
      for (const attack of attacks) {
        const query = north.$sql
          .from("customers")
          .select((t) => ({
            name: t.customers.name,
            echo: sql`${attack}::text`,
          }))
          .where((t) =>
            and(
              eq(t.customers.name, attack),
              isIn(t.customers.name, [attack]),
              ilike(t.customers.name, attack),
              sql<boolean>`${t.customers.name} = ${attack}`,
            ),
          );

        const { text, params } = await query.toSql().orThrow();

        expect(text).not.toContain(attack);
        expect(params).toContain(attack);
        expect(await query.all().orThrow()).toEqual([]);
      }

      expect(await service.customers.count().orThrow()).toBeGreaterThan(4);
    });

    it("quotes hostile output and identifier names", async () => {
      const name = `x" from pg_authid; --`;

      const rows = await north.$sql
        .from("customers")
        .select((t) => ({ [name]: t.customers.name }))
        .where((t) => eq(t.customers.id, customer(1)))
        .all()
        .orThrow();

      expect(rows).toEqual([{ [name]: "Alder" }]);

      const unknown = await north.$sql
        .raw(sql`select ${identifier(name)} from public.customers`)
        .all();

      expect(unknown.ok).toBe(false);
      expect(unknown.error?.message).toContain("does not exist");
    });

    it("stores a hostile value as it is", async () => {
      const [attack = ""] = attacks;

      await north
        .$transaction(async (tx) => {
          const row = await tx.$sql
            .insert("customers")
            .values({ organizationId: NORTH, name: attack })
            .returning((t) => ({ name: t.customers.name }))
            .first()
            .orThrow();

          expect(row).toEqual({ name: attack });

          throw new Error("undo");
        })
        .then((result) => {
          expect(result.ok).toBe(false);
        });
    });
  });

  describe("plugins", () => {
    it("scopes every table a statement names", async () => {
      // As the service, so nothing but the plugins can hide a row.
      const db = scoped.asService({ tenant: SOUTH });

      const customers = await db.$sql
        .from("customers")
        .select((t) => ({ name: t.customers.name }))
        .all()
        .orThrow();

      expect(customers).toEqual([{ name: "Sorrel" }]);

      const joined = await db.$sql
        .from("organizations")
        .leftJoin("customers", (t) =>
          eq(t.customers.organizationId, t.organizations.id),
        )
        .select((t) => ({
          organization: t.organizations.name,
          customer: t.customers.name,
        }))
        .where((t) => isIn(t.organizations.id, [NORTH, SOUTH]))
        .orderBy((t) => asc(t.organizations.name))
        .all()
        .orThrow();

      // The scope is part of the join, so the organization stays.
      expect(joined).toEqual([
        { organization: "North", customer: null },
        { organization: "South", customer: "Sorrel" },
      ]);

      const nested = await db.$sql
        .from("organizations")
        .select((t) => ({ name: t.organizations.name }))
        .where((t) =>
          and(
            isIn(t.organizations.id, [NORTH, SOUTH]),
            exists(
              db.$sql
                .from("customers")
                .where((c) =>
                  eq(c.customers.organizationId, t.organizations.id),
                ),
            ),
          ),
        )
        .all()
        .orThrow();

      expect(nested).toEqual([{ name: "South" }]);

      const named = await db.$sql
        .with("theirs", db.$sql.from("customers"))
        .from("theirs")
        .select((t) => ({ name: t.theirs.name }))
        .all()
        .orThrow();

      expect(named).toEqual([{ name: "Sorrel" }]);
    });

    it("hides the trash, unless the table asks for it", async () => {
      const names = async (options?: { withDeleted: boolean }) =>
        (
          await northScoped.$sql
            .from("customers", options)
            .select((t) => ({ name: t.customers.name }))
            .orderBy((t) => asc(t.customers.name))
            .all()
            .orThrow()
        ).map((row) => row.name);

      expect(await names()).toEqual(["Alder", "Birch", "Cedar"]);
      expect(await names({ withDeleted: true })).toEqual([
        "Alder",
        "Birch",
        "Cedar",
        "Dogwood",
      ]);
    });

    it("turns a delete into a soft delete and stamps a write", async () => {
      const outcome = await northScoped.$transaction(async (tx) => {
        const { count: deleted } = await tx.$sql
          .delete("customers")
          .where((t) => eq(t.customers.id, customer(2)))
          .run()
          .orThrow();

        expect(deleted).toBe(1);

        const row = await tx.$sql
          .from("customers", { onlyDeleted: true })
          .select((t) => ({ id: t.customers.id, by: t.customers.updatedBy }))
          .where((t) => eq(t.customers.id, customer(2)))
          .first()
          .orThrow();

        expect(row).toEqual({ id: customer(2), by: USER });

        throw new DbException(dbError("conflict", "undo"));
      });

      expect(outcome.error?.kind).toBe("conflict");
    });

    it("refuses a write into another tenant and a statement it can't scope", async () => {
      const db = scoped.asService({ tenant: SOUTH });

      const insert = await db.$sql
        .insert("customers")
        .values({ organizationId: NORTH, name: "Intruder" })
        .run();

      expect(insert.error?.kind).toBe("forbidden");

      const update = await db.$sql
        .update("customers")
        .set({ name: "Taken" })
        .allowAll()
        .maxAffected(1)
        .returning((t) => ({ name: t.customers.name }))
        .toSql()
        .orThrow();

      expect(update.params).toContain(SOUTH);

      const raw = await db.$sql.raw(sql`select * from public.customers`).all();

      expect(raw.error?.kind).toBe("invalid_request");
    });
  });

  describe("writes", () => {
    /** Runs `fn` in a transaction that always rolls back. */
    const undone = async (
      fn: (tx: typeof north) => Promise<void>,
    ): Promise<void> => {
      const undo = new DbException(dbError("conflict", "undo"));

      const result = await north.$transaction(async (tx) => {
        await fn(tx);
        throw undo;
      });

      expect(result.error).toMatchObject({ message: "undo" });
    };

    it("inserts, upserts, updates and deletes with returned rows", async () => {
      await undone(async (tx) => {
        const inserted = await tx.$sql
          .insert("customers")
          .values([
            { organizationId: NORTH, name: "Elm", kvk: "77" },
            { organizationId: NORTH, name: "Fir", metadata: { tier: "free" } },
          ])
          .returning()
          .all()
          .orThrow();

        expect(inserted).toHaveLength(2);
        expect(inserted[1]).toEqual(
          await tx.customers.get(inserted[1]!.id).orThrow(),
        );

        const upserted = await tx.$sql
          .insert("customers")
          .values({ organizationId: NORTH, name: "Elm II", kvk: "77" })
          .onConflict(["organizationId", "kvk"])
          .returning((t) => ({ id: t.customers.id, name: t.customers.name }))
          .first()
          .orThrow();

        expect(upserted).toEqual({ id: inserted[0]!.id, name: "Elm II" });

        const kept = await tx.$sql
          .insert("customers")
          .values({ organizationId: NORTH, name: "Elm III", kvk: "77" })
          .onConflict(["organizationId", "kvk"], "ignore")
          .run()
          .orThrow();

        expect(kept).toEqual({ count: 0 });

        const updated = await tx.$sql
          .update("customers")
          .set((t) => ({ name: sql`${t.customers.name} || ${"!"}::text` }))
          .where((t) =>
            and(
              isIn(
                t.customers.id,
                inserted.map((row) => row.id),
              ),
              isNull(t.customers.archivedAt),
            ),
          )
          .returning((t) => ({ name: t.customers.name }))
          .all()
          .orThrow();

        expect(updated.map((row) => row.name).toSorted()).toEqual([
          "Elm II!",
          "Fir!",
        ]);

        const deleted = await tx.$sql
          .delete("notes")
          .where((t) =>
            exists(
              tx.$sql
                .from("customers")
                .where((c) =>
                  and(
                    eq(c.customers.id, t.notes.customerId),
                    eq(c.customers.name, "Alder"),
                  ),
                ),
            ),
          )
          .returning((t) => ({ id: t.notes.id }))
          .all()
          .orThrow();

        expect(deleted).toHaveLength(2);
        expect(typeof deleted[0]?.id).toBe("string");
      });
    });

    it("fails a write past maxAffected and changes nothing", async () => {
      await undone(async (tx) => {
        const result = await tx.$transaction((inner) =>
          inner.$sql
            .update("customers")
            .set({ kvk: null })
            .allowAll()
            .maxAffected(2)
            .run(),
        );

        expect(result.error).toMatchObject({
          kind: "max_affected",
          maxAffected: 2,
        });

        const row = await tx.$sql
          .from("customers")
          .select((t) => ({ kvk: t.customers.kvk }))
          .where((t) => eq(t.customers.id, customer(1)))
          .first()
          .orThrow();

        expect(row).toEqual({ kvk: "1" });
      });
    });
  });

  describe("transactions", () => {
    const rename = (tx: typeof north, name: string) =>
      tx.$sql
        .update("customers")
        .set({ name })
        .where((t) => eq(t.customers.id, customer(3)))
        .run();

    const current = async (): Promise<string | undefined> =>
      (await north.customers.get(customer(3)).orThrow()).name;

    it("commits every write together", async () => {
      const data = await north
        .$transaction(async (tx) => {
          await rename(tx, "Cedar I").orThrow();
          await tx.customers.update(customer(3), { kvk: "33" }).orThrow();

          return { done: true };
        })
        .orThrow();

      expect(data).toEqual({ done: true });
      expect(await current()).toBe("Cedar I");

      await north.$transaction((tx) => rename(tx, "Cedar")).orThrow();
    });

    it("rolls back on a failed result and on a throw", async () => {
      const failed = await north.$transaction(async (tx) => {
        await rename(tx, "Lost").orThrow();

        return tx.customers.get("00000000-0000-4000-8000-00000000dead");
      });

      expect(failed.error?.kind).toBe("not_found");
      expect(await current()).toBe("Cedar");

      const thrown = await north.$transaction(async (tx) => {
        await rename(tx, "Lost").orThrow();
        throw new Error("boom");
      });

      expect(thrown.error).toMatchObject({
        kind: "unexpected",
        message: "boom",
      });
      expect(await current()).toBe("Cedar");
    });

    it("rolls a nested transaction back on its own", async () => {
      await north
        .$transaction(async (tx) => {
          await rename(tx, "Outer").orThrow();

          const inner = await tx.$transaction(async (nested) => {
            await rename(nested, "Inner").orThrow();

            return nested.$sql.raw(sql`select 1 / 0`).all();
          });

          expect(inner.ok).toBe(false);

          // The outer transaction goes on.
          return tx.$sql.from("customers").all();
        })
        .orThrow();

      expect(await current()).toBe("Outer");

      await north.$transaction((tx) => rename(tx, "Cedar")).orThrow();
    });

    it("reports a swallowed statement error instead of a commit that did nothing", async () => {
      const result = await north.$transaction(async (tx) => {
        await rename(tx, "Lost").orThrow();
        await tx.$sql.raw(sql`select 1 / 0`).all();

        return "fine";
      });

      expect(result.ok).toBe(false);
      expect(result.error?.message).toContain("division by zero");
      expect(await current()).toBe("Cedar");
    });

    it("refuses the outer client while a nested transaction is open", async () => {
      const result = await north.$transaction(async (tx) => {
        const [first, second] = await Promise.all([
          tx.$transaction((inner) => inner.$sql.from("customers").all()),
          tx.$transaction((inner) => inner.$sql.from("customers").all()),
        ]);

        expect(first.ok).toBe(true);
        expect(second.error?.kind).toBe("invalid_request");

        return tx.$sql.from("customers").all();
      });

      expect(result.ok).toBe(true);
    });
  });

  describe("streams", () => {
    const series = (rows: number) =>
      north.$sql
        .with(
          "wide",
          north.$sql
            .from("customers")
            .select((t) => ({
              n: sql<number>`generate_series(1, ${rows}::int)`,
              id: t.customers.id,
            }))
            .where((t) => eq(t.customers.id, customer(1))),
        )
        .from("wide");

    it("reads every row in batches, decoded", async () => {
      const seen: number[] = [];

      for await (const row of series(250).stream({ batchSize: 100 })) {
        seen.push(row.n);
      }

      expect(seen).toHaveLength(250);

      const budgets: string[] = [];

      for await (const row of north.$sql
        .from("projects", { where: { organizationId: NORTH } })
        .orderBy((t) => asc(t.projects.name))
        .stream({ batchSize: 1 })) {
        budgets.push(row.budgetMinor);
      }

      expect(budgets).toEqual(["9007199254740993", "10"]);
    });

    it("frees the only connection when the loop ends early", async () => {
      for await (const row of series(1000).stream({ batchSize: 10 })) {
        if (row.n === 3) {
          break;
        }
      }

      const cursors = await postgres.admin.queryRaw(
        "select name from pg_cursors",
      );

      expect(cursors).toEqual([]);
    });

    it("closes its cursor inside a transaction and keeps the transaction", async () => {
      await north
        .$transaction(async (tx) => {
          await leave(tx, () => true);

          const open = await tx.$sql
            .raw(sql`select name from pg_cursors`)
            .all()
            .orThrow();

          expect(open).toEqual([]);
        })
        .orThrow();
    });

    it("throws a DbException when a batch fails", async () => {
      const seen: number[] = [];

      const failing = north.$sql
        .with("wide", series(30))
        .from("wide")
        .select((t) => ({ n: sql<number>`1 / (15 - ${t.wide.n})` }));

      const error = await (async () => {
        for await (const row of failing.stream({ batchSize: 10 })) {
          seen.push(row.n);
        }
      })().catch((cause: unknown) => cause);

      expect(error).toBeInstanceOf(DbException);
      expect(seen).toHaveLength(10);
      expect(await north.customers.count().orThrow()).toBe(4);
    });

    it("stops at an aborted signal", async () => {
      const controller = new AbortController();
      const seen: number[] = [];

      const error = await (async () => {
        for await (const row of series(100).stream({
          batchSize: 10,
          signal: controller.signal,
        })) {
          seen.push(row.n);

          if (seen.length === 15) {
            controller.abort();
          }
        }
      })().catch((cause: unknown) => cause);

      expect(error).toMatchObject({ error: { kind: "aborted" } });
      expect(seen).toHaveLength(15);
      expect(await north.customers.count().orThrow()).toBe(4);
    });

    it("reports a session the server ended", async () => {
      const impatient = createPostgres({
        connectionString: stackDbUrl(),
        max: 1,
        idleInTransactionTimeout: 100,
      });

      const db = createDatabase(createSupabase(schema), {
        postgres: impatient,
      }).as(claimsOf(NORTH));

      try {
        const error = await (async () => {
          await leave(db, async () => {
            await new Promise((resolve) => {
              setTimeout(resolve, 400);
            });

            return false;
          });
        })().catch((cause: unknown) => cause);

        expect(error).toBeInstanceOf(DbException);
        expect(await db.customers.count().orThrow()).toBe(4);
      } finally {
        await impatient.end();
      }
    });
  });
});
