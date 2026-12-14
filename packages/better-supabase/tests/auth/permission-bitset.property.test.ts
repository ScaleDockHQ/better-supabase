import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import {
  expandPermissionBitset,
  md5Hex,
  permissionCatalog,
} from "../../src/auth/permission-bitset.ts";
import { assertProperty } from "../fixtures/property.ts";

const utf8 = new TextEncoder();

/**
 * The order of `order by key collate "C"` in the hook: the UTF-8 bytes,
 * compared one by one, which is code point order.
 */
function byUtf8(a: string, b: string): number {
  const left = utf8.encode(a);
  const right = utf8.encode(b);

  for (let index = 0; index < Math.min(left.length, right.length); index += 1) {
    const difference = (left[index] ?? 0) - (right[index] ?? 0);

    if (difference !== 0) {
      return difference;
    }
  }

  return left.length - right.length;
}

/** What `better_supabase.permission_bitset` writes: bit i of byte i / 8. */
function encode(all: readonly string[], held: ReadonlySet<string>): string {
  const bytes = new Uint8Array(Math.ceil(all.length / 8));

  for (const [index, key] of all.entries()) {
    if (held.has(key)) {
      bytes[Math.floor(index / 8)] =
        (bytes[Math.floor(index / 8)] ?? 0) + 2 ** (index % 8);
    }
  }

  return btoa(String.fromCodePoint(...bytes))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

/**
 * Key characters where UTF-16 and code point order disagree: the top of the
 * Basic Multilingual Plane next to characters outside it, plus plain ones.
 */
const keyChar = fc.oneof(
  fc.constantFrom("a", "b", ".", "_", "é", "\u{E000}", "\u{FFFF}", "😀"),
  fc.string({ unit: "binary", minLength: 1, maxLength: 1 }),
);

const keys = fc.uniqueArray(fc.string({ unit: keyChar, maxLength: 6 }), {
  maxLength: 40,
});

describe("permission bitset properties", () => {
  it("orders and hashes the catalog like the hook", () => {
    assertProperty(
      fc.property(keys, (input) => {
        const hook = input.toSorted(byUtf8);
        const catalog = permissionCatalog(input);

        expect(catalog.keys).toEqual(hook);
        expect(catalog.hash).toBe(md5Hex(hook.join("\n")).slice(0, 8));
      }),
    );
  });

  it("gives every key the same bit whatever the input order", () => {
    assertProperty(
      fc.property(
        keys.chain((input) =>
          fc.tuple(
            fc.constant(input),
            fc.shuffledSubarray(input, {
              minLength: input.length,
              maxLength: input.length,
            }),
          ),
        ),
        ([input, shuffled]) => {
          expect(permissionCatalog(shuffled)).toEqual(permissionCatalog(input));
        },
      ),
    );
  });

  it("expands to exactly the keys the hook encodes", () => {
    assertProperty(
      fc.property(
        keys.chain((input) => fc.tuple(fc.constant(input), fc.subarray(input))),
        ([input, held]) => {
          const hookOrder = input.toSorted(byUtf8);
          const catalog = permissionCatalog(input);

          const value = {
            h: md5Hex(hookOrder.join("\n")).slice(0, 8),
            b: encode(hookOrder, new Set(held)),
          };

          expect(expandPermissionBitset(catalog, value)).toEqual(
            held.toSorted(byUtf8),
          );
        },
      ),
    );
  });
});
