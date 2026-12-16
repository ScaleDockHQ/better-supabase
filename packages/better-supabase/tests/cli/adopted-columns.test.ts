import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";

import { adoptedTables, primeAdoption } from "../../src/cli/adopted-columns.ts";
import { hasFacts } from "../../src/cli/schema-reader/index.ts";
import { SQL_MODULES } from "../../src/sql/index.ts";

const MODULES: AnyBlocksConfig = {
  profiles: { tables: { profiles: "public.profiles" } },
  trash: {},
};

const text = (name: string): string => SQL_MODULES[name]?.sql ?? "";

// One file, so no earlier test has read these modules.
describe("primeAdoption", () => {
  it("reads no module SQL while the blocks own every table", async () => {
    await primeAdoption(MODULES, { "public.customers": "app" });

    expect(hasFacts(text("profiles"))).toBe(false);
    expect(hasFacts(text("trash"))).toBe(false);
    expect(adoptedTables(MODULES, { "public.customers": "app" })).toStrictEqual(
      [],
    );
  });

  it("reads the defaults of the modules over the app's tables only", async () => {
    const own = { "public.profiles": "app" };

    await primeAdoption(MODULES, own);

    expect(hasFacts(text("profiles"))).toBe(true);
    expect(adoptedTables(MODULES, own).map((table) => table.table)).toContain(
      "profiles",
    );
  });

  it("leaves a refused config to the render that reports it", async () => {
    await expect(
      primeAdoption(
        { tags: { on: ["ghost"] } },
        {},
        { deal: { table: "public.deals", idType: "uuid" } },
      ),
    ).resolves.toBeUndefined();
  });
});
