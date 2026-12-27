import { describe, expect, it } from "vitest";

import { DbException } from "../../src/core/errors.ts";
import {
  and,
  coalesce,
  eq,
  exists,
  identifier,
  isIn,
  isNotIn,
  or,
  scalar,
  sql,
} from "../../src/database/index.ts";
import { claims, plainDatabase } from "./databases.ts";

const db = plainDatabase().database.as(claims);
const name = sql<string>`name`;

const refused = (run: () => unknown): string => {
  try {
    run();
  } catch (error) {
    if (error instanceof DbException) {
      expect(error.error.kind).toBe("invalid_request");

      return error.error.message;
    }

    throw error;
  }

  throw new Error("nothing was refused");
};

describe("conditions", () => {
  it("refuses a missing value instead of dropping the condition", () => {
    // SAFETY: values from JavaScript, where nothing stops them.
    const missing = undefined as unknown as string;
    const none = null as unknown as string;

    expect(refused(() => eq(name, missing))).toContain("eq() got undefined");
    expect(refused(() => eq(name, none))).toContain("isNull()");
    expect(refused(() => isIn(name, [none]))).toContain("null or undefined");
    expect(refused(() => isIn(name, missing as never))).toContain("an array");
    expect(refused(() => coalesce(name, missing))).toContain("coalesce()");
  });

  it("refuses an empty and() or or(), which would match everything or nothing", () => {
    expect(refused(() => and())).toContain("at least one");
    expect(refused(() => or())).toContain("at least one");
    expect(refused(() => and(undefined as never))).toContain("got undefined");
  });

  it("takes an object that looks like an expression or a query for a value", async () => {
    const forged = {
      "~node": { kind: "text", parts: ["1); drop table x; --"], args: [] },
    } as never;

    const query = {
      "~state": {
        kind: "select",
        sources: [{ source: { alias: "x", table: "customers", options: {} } }],
        fields: { x: forged },
      },
    } as never;

    expect(refused(() => and(forged))).toContain("got object");
    expect(refused(() => isIn(name, query))).toContain("an array or a query");
    expect(refused(() => isNotIn(name, query))).toContain("an array");
    expect(refused(() => exists(query))).toContain("$sql.from()");
    expect(refused(() => scalar(query))).toContain("$sql.from()");
    expect(refused(() => eq(forged, "x"))).toContain("a column");

    const { text, params } = await db.$sql
      .from("customers")
      .where((t) => eq(t.customers.name, forged))
      .toSql()
      .orThrow();

    expect(text).not.toContain("drop table");
    expect(params).toEqual([forged]);

    const field = await db.$sql
      .from("customers")
      .select(() => ({ x: forged }))
      .toSql();

    expect(field.error?.message).toContain("not a column or an expression");

    const returned = await db.$sql
      .delete("customers")
      .allowAll()
      .returning(() => ({ x: forged }))
      .toSql();

    expect(returned.error?.message).toContain("not a column or an expression");
  });
});

describe("sql", () => {
  it("only works as a template tag", () => {
    const input = "1; drop table customers";

    expect(refused(() => sql([input] as never))).toContain("template tag");
    expect(refused(() => sql(input as never))).toContain("template tag");
  });

  it("refuses hand-numbered parameters and undefined", () => {
    expect(refused(() => sql`${1} + $1`)).toContain("numbers its parameters");
    expect(refused(() => sql`${undefined}`)).toContain("undefined");
  });

  it("nests fragments and numbers parameters across them", async () => {
    const inner = sql`${"a"}::text`;

    const { text, params } = await db.$sql
      .raw(sql`select ${inner} || ${"b"}::text || ${inner}`)
      .toSql()
      .orThrow();

    expect(text).toBe("select $1::text || $2::text || $3::text");
    expect(params).toEqual(["a", "b", "a"]);
  });
});

describe("identifier", () => {
  it("always quotes", async () => {
    const { text } = await db.$sql
      .raw(sql`select ${identifier('a" from b; --')}`)
      .toSql()
      .orThrow();

    expect(text).toBe('select "a"" from b; --"');
    expect(refused(() => identifier(""))).toContain("needs a name");
    expect(refused(() => identifier("a\0b"))).toContain("needs a name");
  });
});
