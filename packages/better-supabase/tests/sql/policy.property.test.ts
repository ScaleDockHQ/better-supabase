import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import { sqlIdent } from "../../src/core/template.ts";
import { policy, readPolicy, renderPolicy } from "../../src/sql/policy.ts";
import { assertAsyncProperty, assertProperty } from "../fixtures/property.ts";
import { parseOne, sqlName } from "../fixtures/sql-parse.ts";

/*
 * `current_user`, `session_user` and `current_role` name the role of the
 * session in a `to` list, not a role of that name, so they stay out of the
 * generated roles.
 */
const ROLE_KEYWORDS = new Set(["current_user", "session_user", "current_role"]);

/**
 * Every reserved and type or function name keyword of Postgres 17, and some
 * unreserved ones, which may stand bare.
 */
const KEYWORDS =
  "all analyse analyze and any array as asc asymmetric authorization binary both case cast check collate collation column concurrently constraint create cross current_catalog current_date current_schema current_time current_timestamp default deferrable desc distinct do else end except false fetch for foreign freeze from full grant group having ilike in initially inner intersect into is isnull join lateral leading left like limit localtime localtimestamp natural not notnull null offset on only or order outer overlaps placing primary references returning right select similar some symmetric system_user table tablesample then to trailing true union unique user using variadic verbose when where window with abort name text key value position year policy role public none".split(
    " ",
  );

const name = fc.oneof(sqlName, fc.constantFrom(...KEYWORDS));

/*
 * A dot in the schema or table name is out of scope: `Policy.table` holds
 * `schema.table` unquoted, so such a name can't be told apart.
 */
const tablePart = name.filter((part) => !part.includes("."));

const input = fc.record({
  schema: tablePart,
  table: tablePart,
  name,
  command: fc.constantFrom(
    "all" as const,
    "select" as const,
    "insert" as const,
    "update" as const,
    "delete" as const,
  ),
  roles: fc.uniqueArray(
    name.filter((role) => !ROLE_KEYWORDS.has(role) && role !== "none"),
    { minLength: 1, maxLength: 3 },
  ),
  permissive: fc.boolean(),
});

/** The parsed `RoleSpec` of a role: `public` is the keyword, any other a name. */
function roleSpec(role: string): unknown {
  return {
    RoleSpec: expect.objectContaining(
      role === "public"
        ? { roletype: "ROLESPEC_PUBLIC" }
        : { roletype: "ROLESPEC_CSTRING", rolename: role },
    ),
  };
}

const built = input.map((entry) =>
  policy({
    table: `${sqlIdent(entry.schema)}.${sqlIdent(entry.table)}`,
    name: sqlIdent(entry.name),
    command: entry.command,
    roles: entry.roles,
    permissive: entry.permissive,
    using: "true",
  }),
);

describe("renderPolicy properties", () => {
  it("names exactly the policy, table and roles it was given", async () => {
    await assertAsyncProperty(
      fc.asyncProperty(input, async (entry) => {
        const sql = renderPolicy(
          policy({
            table: `${sqlIdent(entry.schema)}.${sqlIdent(entry.table)}`,
            name: sqlIdent(entry.name),
            command: entry.command,
            roles: entry.roles,
            permissive: entry.permissive,
            using: "true",
          }),
        );

        expect(await parseOne(sql)).toEqual({
          stmt: {
            CreatePolicyStmt: expect.objectContaining({
              policy_name: entry.name,
              table: expect.objectContaining({
                schemaname: entry.schema,
                relname: entry.table,
              }),
              cmd_name: entry.command,
              permissive: entry.permissive,
              roles: entry.roles.map(roleSpec),
            }),
          },
        });
      }),
      { numRuns: 200 },
    );
  });

  it("leaves the session's role bare", async () => {
    const sql = renderPolicy(
      policy({ table: "t", name: "p", roles: ["current_user"], using: "true" }),
    );

    expect(await parseOne(sql)).toMatchObject({
      stmt: {
        CreatePolicyStmt: {
          roles: [{ RoleSpec: { roletype: "ROLESPEC_CURRENT_USER" } }],
        },
      },
    });
  });

  it("reads back what it renders", () => {
    assertProperty(
      fc.property(built, (entry) => {
        expect(readPolicy(renderPolicy(entry))).toEqual(entry);
      }),
    );
  });
});
