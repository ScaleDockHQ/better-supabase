import { describe, expect, it } from "vitest";

import type { RelationModel } from "../../../src/cli/gen/model-types.ts";

import { collapseCompositeAliases } from "../../../src/cli/gen/model-relations.ts";

function relation(
  foreignKey: string,
  fkColumns: string[],
  table = "customers",
  direction: "forward" | "reverse" = "forward",
): RelationModel {
  const refColumns = fkColumns.map((column, i) => (i === 0 ? "id" : column));

  return {
    name: table,
    base: table,
    fkColumns,
    refColumns,
    meta: {
      table,
      direction,
      kind: direction === "forward" ? "one" : "many",
      nullable: false,
      foreignKey,
      columns: direction === "forward" ? fkColumns : refColumns,
      references: direction === "forward" ? refColumns : fkColumns,
    },
  };
}

describe("collapseCompositeAliases", () => {
  it("keeps every single in place with all its aliases in input order", () => {
    const first = relation("first", ["customer"]);
    const second = relation("second", ["customer"]);
    const other = relation("other", ["tenant", "customer"]);
    const aliases = ["before", "between", "after"];

    expect(
      collapseCompositeAliases([
        relation("before", ["customer", "tenant"]),
        first,
        relation("between", ["customer", "location"]),
        other,
        second,
        relation("after", ["customer", "tenant", "location"]),
      ]),
    ).toEqual([{ ...first, aliases }, other, { ...second, aliases }]);
    expect(first.aliases).toBeUndefined();
  });

  it("separates quoted names, directions and unmatched composites", () => {
    const single = relation("single", ['x:forward:y"'], "a");
    const collision = relation("collision", ['y"', "tenant"], "a:forward:x");

    const reverse = relation(
      "back",
      ['x:forward:y"', "tenant"],
      "a",
      "reverse",
    );

    const other = relation("other", ['x:forward:y"', "tenant"], "b");
    const empty = relation("empty", []);

    expect(
      collapseCompositeAliases([
        single,
        collision,
        reverse,
        other,
        empty,
        relation('fk"1', ['x:forward:y"', "location"], "a"),
      ]),
    ).toEqual([
      { ...single, aliases: ['fk"1'] },
      collision,
      reverse,
      other,
      empty,
    ]);
  });

  it("groups a reverse relation by the foreign key, not its referenced id", () => {
    const single = relation("owner", ["owner_id"], "tasks", "reverse");
    const other = relation("actor", ["actor_id", "org"], "tasks", "reverse");
    const alias = relation("owned", ["owner_id", "org"], "tasks", "reverse");

    expect(collapseCompositeAliases([other, alias, single])).toEqual([
      other,
      { ...single, aliases: ["owned"] },
    ]);
    expect(collapseCompositeAliases([other, alias])).toEqual([other, alias]);
  });
});
