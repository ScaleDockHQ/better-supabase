import { afterEach, describe, expect, it, vi } from "vitest";

import type { SqlClient } from "../../src/postgres/executor.ts";
import type { AttachablePool } from "../../src/postgres/pool.ts";

import { createSupabase } from "../../src/core/define.ts";
import { createPostgres, escapeLiteral } from "../../src/postgres/pool.ts";
import { fakePgPool } from "../fixtures/fake-pg-pool.ts";
import { schema } from "../fixtures/generated-camel.ts";

function recordingPool(
  answer: (text: string, values: readonly unknown[]) => unknown[] = () => [],
) {
  const values: (readonly unknown[])[] = [];

  const fake = fakePgPool((text, params) => {
    values.push(params);

    return answer(text, params);
  });

  return Object.assign(fake, { values });
}

const settingsSql = (count: number): string =>
  `select ${Array.from({ length: count }, (_, index) => `set_config($${index * 2 + 1}, $${index * 2 + 2}, true)`).join(", ")}`;

/**
 * Statement_timeout, request.jwt.claims, role and
 * idle_in_transaction_session_timeout.
 */
const USER_SQL = settingsSql(4);

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("round trips", () => {
  it("opens the transaction and sets the claims in one message", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.asUser({ sub: "u1" }).queryRaw("select 1");

    // begin and the settings, the statement, the commit.
    expect(fake.messages).toBe(3);
  });

  it("keeps a bare admin statement to one message", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.admin.queryRaw("select 1");

    expect(fake.messages).toBe(1);
  });

  it("carries quotes and backslashes in a claim value through unchanged", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    const nasty = String.raw`it's \ a "claim"; drop table x; --`;
    await pg.asUser({ sub: nasty }).queryRaw("select 1");

    const settings = fake.values.find((values) =>
      values.includes("request.jwt.claims"),
    );

    const claims = settings?.[settings.indexOf("request.jwt.claims") + 1];

    expect(JSON.parse(String(claims))).toMatchObject({ sub: nasty });
  });
});

describe("escapeLiteral", () => {
  it("doubles quotes and backslashes in an escape string", () => {
    expect(escapeLiteral("it's")).toBe(String.raw`E'it''s'`);
    expect(escapeLiteral(String.raw`a\b`)).toBe(String.raw`E'a\\b'`);
    expect(escapeLiteral("")).toBe("E''");
  });

  it("refuses a null byte", () => {
    expect(() => escapeLiteral("a\u0000b")).toThrow(TypeError);
  });
});

describe("createPostgres", () => {
  it("runs an admin query with nothing to set without a transaction, and releases the connection", async () => {
    const fake = recordingPool((text) =>
      text === "select $1::int as n" ? [{ n: 1 }] : [],
    );

    const pg = createPostgres({ pool: fake.pool });

    expect(await pg.admin.queryRaw("select $1::int as n", [1])).toEqual([
      { n: 1 },
    ]);
    expect(fake.log).toEqual(["select $1::int as n"]);
    expect(fake.values[0]).toEqual([1]);
    expect(fake.connections).toBe(1);
    expect(fake.released).toBe(1);
  });

  it("releases the connection when a bare admin query fails", async () => {
    const failure = new Error("syntax error");

    const fake = recordingPool(() => {
      throw failure;
    });

    const pg = createPostgres({ pool: fake.pool });

    await expect(pg.admin.queryRaw("selec 1")).rejects.toBe(failure);
    expect(fake.log).toEqual(["selec 1"]);
    expect(fake.released).toBe(1);
  });

  it("overrides the role's statement timeout per session and per transaction", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg
      .asUser({ sub: "u1" }, { statementTimeout: 60_000 })
      .queryRaw("select 1");
    await pg.executorFor({ sub: "u1" }, { statementTimeout: 100.7 }).rpc!(
      "noop",
      {},
      { schema: "public", errorMappers: [] },
    );
    await pg.transaction((tx) => tx.queryRaw("select 2"), {
      statementTimeout: 120_000,
    });
    await pg.transaction((tx) => tx.queryRaw("select 3"), {
      readOnly: true,
      settings: { "app.job": "export" },
    });

    const timeouts = fake.values
      .filter((values) => values[0] === "statement_timeout")
      .map((values) => values[1]);

    expect(timeouts).toEqual(["60000", "100", "120000"]);
    expect(fake.log.slice(-4)).toEqual([
      "begin read only",
      settingsSql(2),
      "select 3",
      "commit",
    ]);
    expect(() =>
      pg.transaction(async () => 1, { settings: { role: "postgres" } }),
    ).toThrow(TypeError);
  });

  it("caps the statement timeout to the time left before the deadline", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(1_000_000);

    try {
      const fake = recordingPool();
      let deadline: Date | number | undefined = new Date(1_000_000 + 2500);

      const pg = createPostgres({
        pool: fake.pool,
        statementTimeout: 8000,
        getDeadline: () => deadline,
      });

      await pg.admin.queryRaw("select 1");
      deadline = 1_000_000 + 60_000;
      await pg.admin.queryRaw("select 2");
      deadline = 1_000_000 - 5;
      await pg.admin.queryRaw("select 3");
      deadline = undefined;
      await pg.admin.queryRaw("select 4");

      const timeouts = fake.values
        .filter((values) => values[0] === "statement_timeout")
        .map((values) => values[1]);

      expect(timeouts).toEqual(["2000", "8000", "1", "8000"]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("sets a truncated statement timeout per transaction", async () => {
    const fake = recordingPool();

    const pg = createPostgres({
      pool: fake.pool,
      statementTimeout: 1500.9,
      idleInTransactionTimeout: 30_000.5,
    });

    await pg.admin.queryRaw("select 1");
    await pg.anon.queryRaw("select 2");

    expect(fake.log).toEqual([
      "begin",
      settingsSql(2),
      "select 1",
      "commit",
      "begin",
      settingsSql(4),
      "select 2",
      "commit",
    ]);
    expect(fake.values[1]).toEqual([
      "statement_timeout",
      "1500",
      "idle_in_transaction_session_timeout",
      "30000",
    ]);
    expect(fake.values[5]!.slice(0, 2)).toEqual(["statement_timeout", "1500"]);
  });

  it("ends a transaction left idle after 15 s unless told otherwise", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.transaction((tx) => tx.queryRaw("select 1"));

    expect(fake.values[1]).toEqual([
      "idle_in_transaction_session_timeout",
      "15000",
    ]);

    const off = recordingPool();

    const plain = createPostgres({
      pool: off.pool,
      idleInTransactionTimeout: 0,
    });

    await plain.transaction((tx) => tx.queryRaw("select 1"));

    expect(off.log).toEqual(["begin", "select 1", "commit"]);
  });

  it("reports idle-connection errors as error events, never throwing", () => {
    let listener: ((error: Error) => void) | undefined;
    const fake = fakePgPool();

    const pool = {
      ...fake.pool,
      on: (_event: "error", next: (error: Error) => void) => {
        listener = next;
      },
    };

    const betterSupabase = createSupabase(schema);
    const seen: unknown[] = [];
    betterSupabase.on("error", (event) => {
      seen.push(event.error);
      throw new Error("a handler that throws");
    });

    createPostgres({ pool, events: betterSupabase.events });

    const terminated = Object.assign(
      new Error("terminating connection due to administrator command"),
      { code: "57P01" },
    );

    expect(() => listener?.(terminated)).not.toThrow();
    expect(seen).toEqual([
      expect.objectContaining({
        message: "terminating connection due to administrator command",
      }),
    ]);

    const logged: unknown[] = [];
    const quiet = { ...pool };
    createPostgres({
      pool: quiet,
      logger: {
        debug: () => undefined,
        info: () => undefined,
        warn: () => undefined,
        error: (message) => {
          logged.push(message);
          throw new Error("a logger that throws");
        },
      },
    });

    expect(() => listener?.(new Error("connection reset"))).not.toThrow();
    expect(logged).toEqual(["an idle Postgres connection failed"]);
  });

  it("applies Supabase's role timeouts unless set per role", async () => {
    const fake = recordingPool();

    const pg = createPostgres({
      pool: fake.pool,
      statementTimeout: { admin: 60_000, authenticated: 5000 },
    });

    await pg.admin.queryRaw("select 1");
    await pg.asUser({ sub: "u1" }).queryRaw("select 2");
    await pg.anon.queryRaw("select 3");

    const timeouts = fake.values
      .filter((values) => values[0] === "statement_timeout")
      .map((values) => values[1]);

    expect(timeouts).toEqual(["60000", "5000", "3000"]);

    const defaults = recordingPool();
    const plain = createPostgres({ pool: defaults.pool });
    await plain.admin.queryRaw("select 1");

    expect(defaults.log).toEqual(["select 1"]);
  });

  it("builds a SQL executor that runs as the user", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    const executor = pg.executorFor({ sub: "u1" });

    expect(executor.name).toBe("postgres");

    await createSupabase(schema).connect(executor).customers.list();

    expect(fake.log[1]).toBe(USER_SQL);
  });

  it("runs asUser queries as authenticated with the claims set locally", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.asUser({ sub: "u1", tenant_id: "t1" }).queryRaw("select 1");

    expect(fake.log).toEqual(["begin", USER_SQL, "select 1", "commit"]);

    const [, , claimsKey, claims, roleKey, role] = fake.values[1]!;

    expect([claimsKey, roleKey, role]).toEqual([
      "request.jwt.claims",
      "role",
      "authenticated",
    ]);
    expect(JSON.parse(String(claims))).toEqual({
      sub: "u1",
      tenant_id: "t1",
      role: "authenticated",
    });
    expect(fake.values[1]!.slice(0, 2)).toEqual(["statement_timeout", "8000"]);
  });

  it("sets session settings and read-only transactions for a user", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg
      .asUser(
        { sub: "u1" },
        { settings: { "better_supabase.tenant": "t1" }, readOnly: true },
      )
      .queryRaw("select 1");
    await pg.transaction((tx) => tx.queryRaw("select 2"), {
      claims: { sub: "u1" },
      settings: { "app.channel": "api" },
    });

    expect(fake.log[0]).toBe("begin read only");
    expect(fake.log[1]).toBe(settingsSql(5));
    expect(fake.values[1]!.slice(0, 2)).toEqual([
      "better_supabase.tenant",
      "t1",
    ]);
    expect(fake.log[4]).toBe("begin");
    expect(fake.values[5]!.slice(0, 2)).toEqual(["app.channel", "api"]);
    expect(() =>
      pg.executorFor({ sub: "u1" }, { settings: { role: "postgres" } }),
    ).toThrow("use a custom setting with a dot");
    expect(() =>
      pg.asUser({ sub: "u1" }, { settings: { search_path: "x" } }),
    ).toThrow(TypeError);
  });

  it("uses anon for claims without a subject, and for postgres.anon", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.asUser({}).queryRaw("select 1");
    await pg.anon.queryRaw("select 2");

    for (const at of [1, 5]) {
      expect(fake.log[at]).toBe(USER_SQL);

      const values = fake.values[at]!;

      expect(values.slice(0, 2)).toEqual(["statement_timeout", "3000"]);
      expect(JSON.parse(String(values[3]))).toEqual({ role: "anon" });
      expect(values.slice(4, 6)).toEqual(["role", "anon"]);
    }
  });

  it("keeps an explicit anon role even when a subject is present", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.asUser({ sub: "u1", role: "anon" }).queryRaw("select 1");

    expect(fake.values[1]!.slice(4, 6)).toEqual(["role", "anon"]);
  });

  it("refuses roles other than authenticated and anon", () => {
    const pg = createPostgres({ pool: fakePgPool().pool });

    expect(() => pg.asUser({ sub: "u1", role: "service_role" })).toThrow(
      'Cannot run as role "service_role"',
    );
    expect(() =>
      pg.transaction(async () => 1, { claims: { role: "postgres" } }),
    ).toThrow(TypeError);
  });

  it("runs a transaction with claims on one connection, nested transactions included", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });

    const result = await pg.transaction(
      async (tx) => {
        await tx.queryRaw("insert into a values (1)");

        return tx.transaction!(async (inner) => {
          await inner.queryRaw("insert into b values (2)");

          return "done";
        });
      },
      { claims: { sub: "u1" } },
    );

    expect(result).toBe("done");
    expect(fake.log).toEqual([
      "begin",
      USER_SQL,
      "insert into a values (1)",
      "savepoint bsb_sp_1",
      "insert into b values (2)",
      "release savepoint bsb_sp_1",
      "commit",
    ]);
    expect(fake.connections).toBe(1);
    expect(fake.released).toBe(1);
  });

  it("runs a transaction without claims as the connection role", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.transaction((tx) => tx.queryRaw("select 1"));
    await pg.admin.transaction!((tx) => tx.queryRaw("select 2"));

    expect(fake.log).toEqual([
      "begin",
      settingsSql(1),
      "select 1",
      "commit",
      "begin",
      settingsSql(1),
      "select 2",
      "commit",
    ]);
  });

  it("rolls back, releases and rethrows when the callback fails", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });

    await expect(
      pg.transaction(async (tx) => {
        await tx.queryRaw("insert into a values (1)");
        throw new Error("roll back");
      }),
    ).rejects.toThrow("roll back");
    expect(fake.log).toEqual([
      "begin",
      settingsSql(1),
      "insert into a values (1)",
      "rollback",
    ]);
    expect(fake.released).toBe(1);
  });

  it("rethrows the query error even when the rollback fails too", async () => {
    const failure = Object.assign(new Error("duplicate key"), {
      code: "23505",
    });

    const fake = recordingPool((text) => {
      if (text === "insert") {
        throw failure;
      }

      if (text === "rollback") {
        throw new Error("connection lost");
      }

      return [];
    });

    const pg = createPostgres({ pool: fake.pool });

    await expect(pg.transaction((tx) => tx.queryRaw("insert"))).rejects.toBe(
      failure,
    );
    expect(fake.log).toEqual(["begin", settingsSql(1), "insert", "rollback"]);
    expect(fake.released).toBe(1);
  });

  it("propagates a failed connect without releasing anything", async () => {
    const fake = fakePgPool();
    fake.pool.connect = () => Promise.reject(new Error("too many clients"));
    const pg = createPostgres({ pool: fake.pool });

    await expect(pg.admin.queryRaw("select 1")).rejects.toThrow(
      "too many clients",
    );
    expect(fake.released).toBe(0);
  });

  it("ends the pool through end() and Symbol.asyncDispose", async () => {
    const fake = fakePgPool();
    const pg = createPostgres({ pool: fake.pool });
    await pg.end();
    await pg[Symbol.asyncDispose]();

    expect(fake.ended).toBe(2);
  });

  it("opens a pg pool from the connection string or the environment", async () => {
    const explicit = createPostgres({
      connectionString: "postgresql://postgres:postgres@127.0.0.1:1/postgres",
      max: 2,
    });

    await explicit.end();
    vi.stubEnv("SUPABASE_DB_URL", undefined);
    vi.stubEnv("DATABASE_URL", "postgresql://127.0.0.1:1/postgres");
    await createPostgres().end();
    vi.stubEnv("SUPABASE_DB_URL", "postgresql://127.0.0.1:1/postgres");
    await createPostgres().end();
  });

  it("hands the pool it opens to attachDatabasePool once", async () => {
    const attached: AttachablePool[] = [];

    const pg = createPostgres({
      connectionString: "postgresql://postgres:postgres@127.0.0.1:1/postgres",
      idleTimeout: 5000,
      attachDatabasePool: (pool) => {
        attached.push(pool);
      },
    });

    expect(attached).toHaveLength(1);
    expect(attached[0]?.options?.idleTimeoutMillis).toBe(5000);
    expect(typeof attached[0]?.on).toBe("function");

    await pg.end();
  });

  it("does not call attachDatabasePool for a pool passed in", async () => {
    const attach = vi.fn();

    const pg = createPostgres({
      pool: fakePgPool().pool,
      attachDatabasePool: attach,
    });

    expect(attach).not.toHaveBeenCalled();

    await pg.end();
  });

  it("throws what attachDatabasePool throws", () => {
    expect(() =>
      createPostgres({
        connectionString: "postgresql://127.0.0.1:1/postgres",
        attachDatabasePool: () => {
          throw new Error("attach failed");
        },
      }),
    ).toThrow("attach failed");
  });

  it("falls back to the Vercel Postgres connection strings", async () => {
    vi.stubEnv("SUPABASE_DB_URL", undefined);
    vi.stubEnv("DATABASE_URL", "");
    vi.stubEnv("POSTGRES_URL", undefined);
    vi.stubEnv("POSTGRES_URL_NON_POOLING", "postgresql://127.0.0.1:1/postgres");
    await createPostgres().end();
    vi.stubEnv("POSTGRES_URL", "postgresql://127.0.0.1:1/postgres");
    await createPostgres().end();
  });

  it("needs a connection string when no pool or environment is set", () => {
    vi.stubEnv("SUPABASE_DB_URL", undefined);
    vi.stubEnv("DATABASE_URL", undefined);
    vi.stubEnv("POSTGRES_URL", undefined);
    vi.stubEnv("POSTGRES_URL_NON_POOLING", undefined);

    expect(() => createPostgres()).toThrow(
      "createPostgres needs a connectionString or one of $SUPABASE_DB_URL, $DATABASE_URL, $POSTGRES_URL, $POSTGRES_URL_NON_POOLING",
    );
  });
});

describe("nested transactions", () => {
  it("runs a nested transaction in a savepoint and rolls back only that step", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });

    await pg.transaction(async (tx) => {
      await expect(
        tx.transaction?.(async (inner) => {
          await inner.queryRaw("select 1");
          throw new Error("step failed");
        }),
      ).rejects.toThrow("step failed");

      await tx.transaction?.((inner) => inner.queryRaw("select 2"));
    });

    expect(fake.log).toEqual([
      "begin",
      settingsSql(1),
      "savepoint bsb_sp_1",
      "select 1",
      "rollback to savepoint bsb_sp_1",
      "savepoint bsb_sp_2",
      "select 2",
      "release savepoint bsb_sp_2",
      "commit",
    ]);
  });

  it("binds an executor to one transaction with transactionFor", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });

    const executor = await pg.transactionFor?.({ sub: "u1" }, (bound) =>
      Promise.resolve(bound),
    );

    expect(executor?.name).toBe("postgres");
    expect(fake.log.at(-1)).toBe("commit");
  });
});

describe("the end of a transaction", () => {
  it("refuses a statement sent after it, which would run without the claims", async () => {
    const fake = recordingPool();
    const pg = createPostgres({ pool: fake.pool });
    let leaked: SqlClient | undefined;

    await pg.asUser({ sub: "u1" }).transaction!(async (client) => {
      leaked = client;
    });

    const sent = fake.messages;

    await expect(leaked!.queryRaw("select 1")).rejects.toMatchObject({
      error: { kind: "invalid_request" },
    });
    await expect(leaked!.transaction!(async () => 1)).rejects.toMatchObject({
      error: { kind: "invalid_request" },
    });
    expect(fake.messages).toBe(sent);
  });

  it("reports the server's reason when the session ends between statements", async () => {
    const fake = recordingPool();
    const connect = fake.pool.connect.bind(fake.pool);
    const reason = Object.assign(new Error("idle timeout"), { code: "25P03" });
    let listeners = 0;

    fake.pool.connect = async () => {
      const client = await connect();
      let lost: ((error: Error) => void) | undefined;

      return {
        ...client,
        query: async (text, values) => {
          if (text === "select 1") {
            lost?.(reason);
            throw new Error("Client is not queryable");
          }

          return client.query(text, values);
        },
        on: (_event, listener) => {
          listeners += 1;
          lost = listener;
        },
        off: () => {
          listeners -= 1;
        },
      };
    };

    const pg = createPostgres({ pool: fake.pool });

    await expect(pg.asUser({ sub: "u1" }).queryRaw("select 1")).rejects.toBe(
      reason,
    );
    expect(listeners).toBe(0);
    expect(fake.released).toBe(1);
  });
});
