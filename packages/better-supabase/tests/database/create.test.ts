import { describe, expect, it } from "vitest";

import type { PostgrestClientLike } from "../../src/core/postgrest-executor.ts";
import type { RoleBinding } from "../../src/database/index.ts";

import { createSupabase } from "../../src/core/define.ts";
import { DbException } from "../../src/core/errors.ts";
import { createDatabase, sql } from "../../src/database/index.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import { fakePgPool } from "../fixtures/fake-pg-pool.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { TENANT, USER, claims, plainDatabase } from "./databases.ts";

/** The claims and role the last transaction was opened with. */
function recorded() {
  const values: (readonly unknown[])[] = [];

  const built = plainDatabase((text, params) => {
    if (text.startsWith("select set_config")) {
      values.push(params);
    }

    return [];
  });

  return { ...built, last: () => values.at(-1) ?? [] };
}

const settingOf = (values: readonly unknown[], name: string): unknown =>
  values[values.indexOf(name) + 1];

describe("an unbound database", () => {
  const { database } = plainDatabase();

  it("has no query surface", () => {
    for (const name of [
      "customers",
      "$sql",
      "$transaction",
      "$rpc",
      "$client",
      "$executor",
    ]) {
      expect(() => (database as never)[name]).toThrow(/bind a role first/);
    }

    expect(Object.keys(database)).toEqual(["as", "asAnon", "asService"]);
    expect("then" in database).toBe(false);
  });

  it("can't be given one", () => {
    expect(() => {
      Object.assign(database, { customers: {} });
    }).toThrow(TypeError);
  });
});

describe("as", () => {
  it("runs with the claims and their role", async () => {
    const { database, last } = recorded();
    await database.as(claims).$sql.from("customers").all().orThrow();

    expect(settingOf(last(), "role")).toBe("authenticated");
    expect(JSON.parse(String(settingOf(last(), "request.jwt.claims")))).toEqual(
      claims,
    );
  });

  it.each(["service_role", "postgres", "supabase_admin", ""])(
    "refuses the role %j from claims",
    (role) => {
      const { database } = plainDatabase();

      expect(() => database.as({ sub: USER, role })).toThrow(/can't bind/);
    },
  );

  it("needs claims", () => {
    const { database } = plainDatabase();

    expect(() => database.as(undefined as never)).toThrow(/verified claims/);
    expect(() => database.as("token" as never)).toThrow(/verified claims/);
  });

  it("copies the claims, so changing them later changes nothing", async () => {
    const { database, last } = recorded();
    const own = { ...claims, app_metadata: { roles: ["user"] } };
    const db = database.as(own);

    own.sub = "someone-else" as never;
    own.app_metadata.roles.push("admin");
    await db.$sql.from("customers").all().orThrow();

    expect(
      JSON.parse(String(settingOf(last(), "request.jwt.claims"))),
    ).toMatchObject({ sub: USER, app_metadata: { roles: ["user"] } });
  });

  it("does not let the context replace who the db runs as", () => {
    const { database } = plainDatabase();

    const db = database.as(claims, {
      tenant: TENANT,
      context: {
        purpose: "support",
        actor: { id: "root", kind: "service" },
        claims: { role: "service_role" },
      },
    });

    expect(db.$context).toMatchObject({
      purpose: "support",
      tenant: TENANT,
      actor: { id: USER, kind: "user" },
      claims,
    });
  });
});

describe("asAnon and asService", () => {
  it("binds the visitor role", async () => {
    const { database, last } = recorded();
    await database.asAnon().$sql.from("plans").all().orThrow();

    expect(settingOf(last(), "role")).toBe("anon");
    expect(database.asAnon().$context.actor?.kind).toBe("anon");
  });

  it("runs the service as the connection's own role", async () => {
    const { database, fake } = plainDatabase();
    const db = database.asService();
    await db.$sql.from("plans").all().orThrow();

    expect(fake.log.some((text) => text.includes("set_config"))).toBe(false);
    expect(db.$context.actor?.kind).toBe("service");
  });

  it("applies session options to every role", async () => {
    const { database, fake, last } = recorded();
    const session = { readOnly: true, statementTimeout: 50 };

    for (const db of [
      database.as(claims, { session }),
      database.asAnon({ session }),
      database.asService({ session }),
    ]) {
      await db.$sql.from("plans").all().orThrow();

      expect(fake.log).toContain("begin read only");
      expect(settingOf(last(), "statement_timeout")).toBe("50");

      fake.log.length = 0;

      await db.$transaction((tx) => tx.$sql.from("plans").all()).orThrow();

      expect(fake.log[0]).toBe("begin read only");

      fake.log.length = 0;
    }
  });
});

describe("over PostgREST", () => {
  const bindings: RoleBinding[] = [];

  const database = createDatabase(createSupabase(schema), {
    client: (binding) => {
      bindings.push(binding);

      // SAFETY: nothing in these tests sends a request.
      return {} as PostgrestClientLike;
    },
  });

  it("asks for a client that is exactly the bound role", () => {
    database.as(claims);
    database.asAnon();
    database.asService();

    expect(bindings).toEqual([
      { role: "authenticated", claims },
      { role: "anon" },
      { role: "service_role" },
    ]);
    expect(() => database.as({ role: "service_role" })).toThrow(/can't bind/);
  });

  it("has the repositories and says what is missing", async () => {
    // SAFETY: a caller without types.
    const db = database.as(claims) as unknown as {
      customers: object;
      $sql: object;
      $transaction(fn: () => Promise<void>): PromiseLike<unknown>;
    };

    expect(db.customers).toHaveProperty("list");
    expect(() => db.$sql).toThrow(DbException);
    expect(() => db.$sql).toThrow(/needs direct Postgres/);
    expect(await db.$transaction(async () => {})).toMatchObject({
      ok: false,
      error: { kind: "unsupported" },
    });
    expect(Object.keys(db)).not.toContain("$sql");
  });
});

describe("a shared definition", () => {
  it("keeps connect() working next to it", async () => {
    const fake = fakePgPool();
    const definition = createSupabase(schema);
    const postgres = createPostgres({ pool: fake.pool });
    createDatabase(definition, { postgres }).as(claims);

    const db = definition.connect(postgres.executorFor(claims));
    await db.customers.list().orThrow();

    expect(fake.connections).toBe(1);
    expect("$sql" in db).toBe(false);
  });

  it("runs raw statements through the bound role", async () => {
    const { database, fake, last } = recorded();
    await database
      .as(claims)
      .$sql.raw(sql`select ${1}::int`)
      .all()
      .orThrow();

    expect(fake.log).toContain("select $1::int");
    expect(settingOf(last(), "role")).toBe("authenticated");
  });
});
