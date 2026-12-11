import { describe, expect, it } from "vitest";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

/**
 * A record with an archive names its hard delete `purge_*` (ADR 1293): a module
 * that defines `archive_<x>` and `delete_<x>` also defines `purge_<x>`, so
 * `delete_<x>` is only the deprecated alias of it. `DELETE_BY_DECISION` lists
 * the deletes that stay by decision: an invoice that is still a draft is
 * deleted, not purged, and an issued one is voided (ADR 1293). Never add to it
 * without an ADR.
 */
const DELETE_BY_DECISION: readonly string[] = ["invoices.delete_invoice"];

const FUNCTION = /create or replace function "[^"]+"\."([a-z_0-9]+)"/g;

/** The functions every module defines, by module, rendered together once. */
function definedFunctions(): ReadonlyMap<string, ReadonlySet<string>> {
  const modules = Object.keys(SQL_MODULES).filter(
    (module) => module !== "pgtap",
  );

  const files = renderBlocks(modules, {
    modules: { usage: { options: { history: true } } },
  });

  return new Map(
    modules.map((module) => {
      const sql = files
        .filter((file) => file.module === module)
        .map((file) => file.contents)
        .join("\n");

      return [
        module,
        new Set([...sql.matchAll(FUNCTION)].map((match) => match[1] ?? "")),
      ];
    }),
  );
}

describe("delete and purge function names", () => {
  // Renders every module once: 14.8 s in the unit time budget and past the 20 s
  // default on a loaded CI shard, like the render of every module in registry.test.ts.
  it(
    "gives every record with an archive a purge function",
    { timeout: 60_000 },
    () => {
      const missing = [...definedFunctions()]
        .flatMap(([module, defined]) =>
          [...defined]
            .filter((name) => name.startsWith("delete_"))
            .filter((name) => {
              const entity = name.slice("delete_".length);

              return (
                (defined.has(`archive_${entity}`) ||
                  defined.has(`archive_${entity.replace(/s$/, "")}`)) &&
                !defined.has(`purge_${entity}`)
              );
            })
            .map((name) => `${module}.${name}`),
        )
        .toSorted();

      expect(missing).toStrictEqual([...DELETE_BY_DECISION].toSorted());
    },
  );
});
