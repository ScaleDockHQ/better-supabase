import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import {
  decodeBoundCursor,
  decodeCursor,
  decodePageCursor,
  encodeBoundCursor,
  encodeCursor,
  encodePageCursor,
  sortKey,
} from "../../src/core/cursor.ts";
import { encodeValue } from "../../src/ir/wire.ts";
import { assertProperty } from "../fixtures/property.ts";

/** Any UTF-16 text, lone surrogates included. */
const anyText = fc.string({
  unit: fc
    .integer({ min: 0, max: 0xff_ff })
    .map((unit) => String.fromCodePoint(unit)),
});

/** Any well-formed text: every code point, astral planes included. */
const unicodeText = fc.string({ unit: "binary" });

/** A cursor value as `page()` writes it: `encodeValue` of a sort column. */
const sortValue = fc.oneof(
  unicodeText,
  anyText,
  fc.integer(),
  fc.double({ noNaN: true, noDefaultInfinity: true }),
  fc.boolean(),
  fc.constant(null),
  fc.bigInt().map(encodeValue),
  fc.date({ noInvalidDate: true }).map(encodeValue),
);

describe("cursor properties", () => {
  it("decodes an encoded cursor to its values", async () => {
    await assertProperty(
      fc.property(fc.array(fc.jsonValue()), (values) => {
        expect(decodeCursor(encodeCursor(values))).toEqual(
          JSON.parse(JSON.stringify(values)),
        );
      }),
    );
  });

  it("decodes a bound cursor to its values under its own sort only", async () => {
    await assertProperty(
      fc.property(
        fc.array(sortValue, { maxLength: 5 }),
        unicodeText,
        unicodeText,
        (values, sort, other) => {
          const cursor = encodeBoundCursor(values, sortKey(sort));

          expect(cursor).toMatch(/^[\w-]*$/);
          expect(decodeBoundCursor(cursor, sortKey(sort))).toEqual({
            values: JSON.parse(JSON.stringify(values)),
          });

          expect(decodeBoundCursor(cursor, sortKey(other))).toEqual(
            sortKey(other) === sortKey(sort)
              ? { values: JSON.parse(JSON.stringify(values)) }
              : { invalid: "sort" },
          );
        },
      ),
    );
  });

  it("round-trips block list keys of any text", async () => {
    await assertProperty(
      fc.property(fc.array(fc.oneof(unicodeText, anyText)), (keys) => {
        expect(decodePageCursor(encodePageCursor(keys))).toEqual({
          ok: true,
          data: keys,
          error: null,
        });
      }),
    );
  });

  it("never throws on a string that is not a cursor", async () => {
    const garbage = fc.oneof(
      anyText,
      fc.base64String(),
      fc.json().map((json) => btoa(json).replaceAll("=", "")),
    );

    await assertProperty(
      fc.property(garbage, unicodeText, (text, sort) => {
        const values = decodeCursor(text);
        const page = decodePageCursor(text);
        const bound = decodeBoundCursor(text, sortKey(sort));

        expect(values === undefined || Array.isArray(values)).toBe(true);
        expect(
          page.ok ||
            (page.error.kind === "invalid_input" &&
              page.error.hint === "CURSOR_INVALID"),
        ).toBe(true);
        expect(
          "values" in bound
            ? Array.isArray(bound.values)
            : ["cursor", "sort"].includes(bound.invalid),
        ).toBe(true);
      }),
    );
  });
});
