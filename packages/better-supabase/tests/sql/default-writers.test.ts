import { beforeAll, describe, expect, it } from "vitest";

import { defaultWritersOf } from "../../src/cli/adopted-columns.ts";
import { computedWrites } from "../../src/cli/plpgsql-text-writes.ts";
import { primeSchemaTexts } from "../../src/cli/sql-facts.ts";
import { moduleContext, SQL_MODULES } from "../../src/sql/index.ts";

const names = Object.keys(SQL_MODULES);

let writes: readonly ReadonlyMap<string, ReadonlySet<string>>[] = [];

// Rendering and parsing every module's default SQL is the whole cost of this
// file: about 2 s on a laptop and 9 s on CI with coverage. It runs once here so
// the test below only compares sets.
beforeAll(async () => {
  const texts = names.map((name) => {
    try {
      return SQL_MODULES[name]!.sql;
    } catch {
      return "";
    }
  });

  await primeSchemaTexts(texts);
  writes = texts.map((text) => computedWrites([text]));
}, 60_000);

describe("defaultWritersOf", () => {
  // The adoption check renders only these modules to find what is written
  // into a module's tables by default, so no other module may write there.
  it("names every module whose default render writes into a module's tables", () => {
    const strays = names.flatMap((name) => {
      const tables = SQL_MODULES[name]!.names?.tables ?? {};
      const ctx = moduleContext(name, {});

      const own = Object.keys(tables)
        .filter((logical) => ctx.hasTable(logical))
        .map((logical) => {
          const { schema, name: table } = ctx.tableName(logical);

          return `${schema}.${table}`;
        });

      const writers = new Set(defaultWritersOf(name));

      return names.flatMap((other, index) =>
        !writers.has(other) && own.some((table) => writes[index]!.has(table))
          ? [`${other} writes into ${name}`]
          : [],
      );
    });

    expect(strays).toEqual([]);
    expect(defaultWritersOf("memberships")).toContain("sso");
    expect(defaultWritersOf("attachments")).toContain("inbox");
  });
});
