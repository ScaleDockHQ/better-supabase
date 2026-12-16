import { beforeAll, describe, expect, it } from "vitest";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import LEFT from "./status-columns.json" with { type: "json" };

const TABLE = /^create table (?:if not exists )?"?\w+"?\."?(\w+)"?/;

// A column whose name says where its record stands, with its own value list.
const STATUS =
  /^\s+"(\w*(?:status|state|stage|phase))" .*check \("\1" (?:is null or "\1" )?in (\([^)]*\))/;

interface StatusColumn {
  readonly module: string;
  readonly column: string;
  readonly states: string;
}

/** The status columns with a value list that every module together creates. */
function statusColumns(): readonly StatusColumn[] {
  const columns = new Map<string, StatusColumn>();

  for (const { module, kind, contents } of renderBlocks(
    Object.keys(SQL_MODULES),
    {},
  )) {
    let table = "";

    for (const line of kind === "schema" ? contents.split("\n") : []) {
      table = TABLE.exec(line)?.[1] ?? table;
      const [, name, states = ""] = STATUS.exec(line) ?? [];

      if (name !== undefined) {
        const column = `${table}.${name}`;
        columns.set(column, { module, column, states });
      }
    }
  }

  return [...columns.values()];
}

/** Each declared column, with the states its machine has without options. */
const DECLARED = new Map<string, string>(
  Object.values(SQL_MODULES).flatMap((module) =>
    (module.machines ?? []).map((machine) => {
      const table = module.names?.tables[machine.table];

      const states = machine.states
        .filter((state) => machine.flagged?.[state] === undefined)
        .map((state) => `'${state}'`);

      return [
        `${table?.name}.${table?.columns[machine.column ?? "status"]}`,
        `(${states.join(", ")})`,
      ] as const;
    }),
  ),
);

describe("status columns", () => {
  let columns: readonly StatusColumn[] = [];

  beforeAll(() => {
    columns = statusColumns();
  }, 60_000);

  // Declare a new status column in the module's `machines` (ADR 1434). This
  // list is what is left to move, so it only gets shorter.
  it("has no status check outside a declared machine, but for the ones left", () => {
    const left = Object.groupBy(
      columns.filter(({ column }) => !DECLARED.has(column)),
      ({ module }) => module,
    );

    expect(
      Object.fromEntries(
        Object.entries(left).map(([module, found]) => [
          module,
          (found ?? []).map(({ column }) => column).toSorted(),
        ]),
      ),
    ).toEqual(LEFT);
  });

  it("checks a declared column for the states of its machine", () => {
    const checked = new Map(
      columns.map(({ column, states }) => [column, states]),
    );

    const wrong = [...DECLARED]
      // The orders column has no check: an app's own machine may add a status.
      .filter(([column]) => column !== "orders.status")
      .filter(([column, states]) => checked.get(column) !== states)
      .map(([column, states]) => `${column}: ${states}`);

    expect(wrong).toEqual([]);
  });
});
