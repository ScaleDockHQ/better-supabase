import { describe, expect, it, vi } from "vitest";

import { DbException, dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { sql } from "../../src/database/index.ts";
import { claims, plainDatabase, statements } from "./databases.ts";

const pgError = (code: string, message: string) =>
  Object.assign(new Error(message), { code });

/** Answers `fetch` from a cursor over `rows` rows. */
const cursorOf = (rows: number) => {
  let at = 0;

  return (text: string): unknown[] => {
    const size = Number(/^fetch forward (\d+)/.exec(text)?.[1] ?? 0);

    const batch = Array.from({ length: Math.min(size, rows - at) }, (_, i) => ({
      row: { n: at + i },
    }));

    at += batch.length;

    return batch;
  };
};

describe("stream", () => {
  const numbers = (
    db: ReturnType<ReturnType<typeof plainDatabase>["database"]["as"]>,
  ) => db.$sql.from("customers").select(() => ({ n: sql<number>`1` }));

  it("declares, fetches until a short batch, closes and commits", async () => {
    const { database, fake } = plainDatabase(cursorOf(5));
    const seen: number[] = [];

    for await (const { n } of numbers(database.as(claims)).stream({
      batchSize: 2,
    })) {
      seen.push(n);
    }

    expect(seen).toEqual([0, 1, 2, 3, 4]);

    const sent = statements(fake.log);

    expect(sent[0]).toMatch(
      /^declare "bsb_stream_\d+" no scroll cursor for select row_to_json/,
    );
    expect(sent.slice(1, 4).every((text) => text.startsWith("fetch"))).toBe(
      true,
    );
    expect(sent[4]).toMatch(/^close "bsb_stream_\d+"$/);
    expect(fake.log.at(-1)).toBe("commit");
    expect(fake.released).toBe(1);
  });

  it("opens no connection until it is read", async () => {
    const { database, fake } = plainDatabase();
    const stream = numbers(database.as(claims)).stream();

    expect(fake.connections).toBe(0);

    await stream.return();

    expect(fake.connections).toBe(0);
  });

  it("throws a mistake, a bad batch size and an aborted signal before connecting", async () => {
    const { database, fake } = plainDatabase();
    const db = database.as(claims);

    const next = async (stream: AsyncGenerator) =>
      stream.next().then(
        () => undefined,
        (error: unknown) =>
          error instanceof DbException ? error.error.kind : error,
      );

    expect(await next(numbers(db).limit(-1).stream())).toBe("invalid_request");
    expect(await next(numbers(db).stream({ batchSize: 0 }))).toBe(
      "invalid_request",
    );
    expect(
      await next(numbers(db).stream({ signal: AbortSignal.abort() })),
    ).toBe("aborted");
    expect(fake.connections).toBe(0);
  });

  it("rolls back and frees the connection when a fetch fails", async () => {
    const { database, fake, definition } = plainDatabase((text) => {
      if (text.startsWith("fetch")) {
        throw pgError("57014", "canceling statement due to statement timeout");
      }

      return [];
    });

    const errors: unknown[] = [];
    definition.events.on("error", ({ table, error }) => {
      errors.push([table, error.kind]);
    });

    await expect(
      numbers(database.as(claims)).stream().next(),
    ).rejects.toMatchObject({ error: { kind: "timeout" } });
    expect(fake.log.at(-1)).toBe("rollback");
    expect(fake.log.some((text) => text.startsWith("close"))).toBe(false);
    expect(fake.released).toBe(1);
    expect(errors).toEqual([["customers", "timeout"]]);
  });

  it("reports a connection that can't be opened", async () => {
    const { database, fake } = plainDatabase();
    fake.pool.connect = () =>
      Promise.reject(pgError("08006", "connection refused"));

    await expect(
      numbers(database.as(claims)).stream().next(),
    ).rejects.toMatchObject({ error: { kind: "network" } });
  });
});

describe("$transaction", () => {
  it("unwraps a Result, passes a value and maps a thrown DbException", async () => {
    const { database, fake } = plainDatabase();
    const db = database.as(claims);

    expect(await db.$transaction(async () => 1)).toEqual(ok(1));
    expect(await db.$transaction(async () => ok(2))).toEqual(ok(2));
    expect(fake.log.filter((text) => text === "commit")).toHaveLength(2);

    const error = dbError("conflict", "taken");

    expect(await db.$transaction(async () => err(error))).toMatchObject({
      ok: false,
      error,
    });
    expect(
      await db.$transaction(async () => {
        throw new DbException(error);
      }),
    ).toMatchObject({ ok: false, error });
    expect(fake.log.filter((text) => text === "rollback")).toHaveLength(2);
  });

  it("logs what a callback threw, because the Result keeps only its message", async () => {
    const { database, definition } = plainDatabase();

    const log = vi
      .spyOn(definition.events.logger, "error")
      .mockImplementation(() => {});

    const cause = new TypeError("bug");

    const result = await database.as(claims).$transaction(async () => {
      throw cause;
    });

    expect(result.error).toMatchObject({ kind: "unexpected", message: "bug" });
    expect(log).toHaveBeenCalledWith("a $transaction() threw", { cause });
  });

  it("returns a failed commit", async () => {
    const { database } = plainDatabase((text) => {
      if (text === "commit") {
        throw pgError("40001", "could not serialize access");
      }

      return [];
    });

    const result = await database.as(claims).$transaction(async () => 1);

    expect(result.ok).toBe(false);
    expect(result.error?.message).toContain("serialize");
  });

  it("keeps `$sql` and `$transaction` on every db made from tx", async () => {
    const { database, fake } = plainDatabase();

    await database
      .as(claims)
      .$transaction(async (tx) => {
        await tx.$with({ tenant: "t" }).$sql.from("customers").all().orThrow();
        await tx.$withoutPlugins().$sql.from("customers").all().orThrow();
        await tx.customers.list().orThrow();
      })
      .orThrow();

    expect(fake.connections).toBe(1);
  });
});
