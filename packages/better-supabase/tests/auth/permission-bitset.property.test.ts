import * as fc from "fast-check";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../src/lite/runtime.ts";

import {
  expandPermissionBitset,
  md5Hex,
  permissionCatalog,
} from "../../src/auth/permission-bitset.ts";
import { getLite } from "../../src/lite/runtime.ts";
import { bootstrapPermissionsSql } from "../../src/sql/modules/permissions-keys.ts";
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
  it("orders and hashes the catalog like the hook", async () => {
    await assertProperty(
      fc.property(keys, (input) => {
        const hook = input.toSorted(byUtf8);
        const catalog = permissionCatalog(input);

        expect(catalog.keys).toEqual(hook);
        expect(catalog.hash).toBe(md5Hex(hook.join("\n")).slice(0, 8));
      }),
    );
  });

  it("gives every key the same bit whatever the input order", async () => {
    await assertProperty(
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

  it("expands to exactly the keys the hook encodes", async () => {
    await assertProperty(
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

/** `better_supabase.permission_bitset` as the permissions module writes it. */
function bitsetFunction(): string {
  const sql = bootstrapPermissionsSql("null::uuid");

  return sql.slice(
    0,
    sql.indexOf(
      "\n\nrevoke execute on function better_supabase.permission_bitset",
    ),
  );
}

/**
 * What `permission_claims_bitset` computes from a catalog: its keys in `collate
 * "C"` order, the hash of them and the bitset of the held ones.
 */
const HOOK = `with catalog as (
  select coalesce(array_agg(k order by k collate "C"), '{}'::text[]) as keys
  from unnest($1::text[]) k
)
select keys, left(md5(array_to_string(keys, E'\\n')), 8) as h,
  better_supabase.permission_bitset(keys, $2::text[]) as b
from catalog`;

interface HookRow {
  readonly keys: readonly string[];
  readonly h: string;
  readonly b: string;
}

// PGlite is Postgres 17 built to WebAssembly, in a UTF-8 database, so
// `collate "C"` compares the UTF-8 bytes as on a hosted project.
describe("permission bitset against Postgres", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await connection.driver.exec(
      `create schema if not exists better_supabase;\n${bitsetFunction()}`,
    );
  });

  afterAll(async () => {
    await connection?.close();
  });

  it("orders, hashes and expands the catalog as the hook does", async () => {
    await assertProperty(
      fc.property(
        keys
          // Postgres text holds no NUL.
          .map((input) => input.filter((key) => !key.includes("\0")))
          .chain((input) => fc.tuple(fc.constant(input), fc.subarray(input))),
        async ([input, held]) => {
          const result = await connection!.driver.query(HOOK, [input, held]);
          // SAFETY: the query selects these three columns of these types.
          const [row] = result.rows as HookRow[];
          const catalog = permissionCatalog(input);

          expect(catalog.keys).toEqual(row?.keys);
          expect(catalog.hash).toBe(row?.h);
          expect(
            expandPermissionBitset(catalog, { h: row?.h, b: row?.b }),
          ).toEqual(held.toSorted(byUtf8));
        },
      ),
      { numRuns: 200 },
    );
  });
});
