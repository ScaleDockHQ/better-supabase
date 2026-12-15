import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import { claimSql, sqlIdent, sqlString } from "../../src/core/template.ts";
import { assertAsyncProperty } from "../fixtures/property.ts";
import { parseOne, sqlName, sqlText } from "../fixtures/sql-parse.ts";

/** The string constant of an `A_Const` node. */
const text = (value: string): { readonly A_Const: unknown } => ({
  A_Const: {
    sval: { sval: value },
    isnull: false,
    location: expect.any(Number),
  },
});

describe("SQL quoting properties", () => {
  it("parses a quoted literal and name back to exactly the value", async () => {
    await assertAsyncProperty(
      fc.asyncProperty(sqlText, sqlName, async (value, name) => {
        const parsed = await parseOne(
          `select ${sqlString(value)} as ${sqlIdent(name)}`,
        );

        expect(parsed).toEqual({
          stmt: {
            SelectStmt: expect.objectContaining({
              targetList: [
                {
                  ResTarget: {
                    name,
                    val: text(value),
                    location: expect.any(Number),
                  },
                },
              ],
            }),
          },
        });
      }),
    );
  });

  it("reads the claim path it was given, key by key", async () => {
    const key = sqlText.filter((part) => part !== "" && !part.includes("."));

    await assertAsyncProperty(
      fc.asyncProperty(
        fc.array(key, { minLength: 1, maxLength: 4 }),
        async (keys) => {
          const parsed = await parseOne(`select ${claimSql(keys.join("."))}`);
          const constants: unknown[] = [];

          // Every string constant in the tree, in order.
          JSON.stringify(parsed, (field, node: unknown) => {
            if (field === "A_Const") {
              constants.push(node);
            }

            return node;
          });

          expect(parsed.error).toBeUndefined();
          expect(constants).toEqual(keys.map((value) => text(value).A_Const));
        },
      ),
      { numRuns: 100 },
    );
  });
});
