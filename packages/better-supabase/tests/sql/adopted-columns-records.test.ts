import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";

import {
  adoptedColumnProblems,
  adoptedTables,
  primeAdoption,
} from "../../src/cli/adopted-columns.ts";
import { hasFacts } from "../../src/cli/schema-reader/index.ts";
import { SQL_MODULES } from "../../src/sql/index.ts";
import { modulePermissionKeys } from "../../src/sql/introspect.ts";
import { adoptedTablesOf } from "../helpers/facts.ts";

const SUBJECTS = { product: { table: "public.products", idType: "uuid" } };

const MODULES: AnyBlocksConfig = {
  tags: {
    on: {
      product: {
        links: {
          table: "public.product_tags",
          subject: "product_id",
          tag: "tag_id",
          tenant: "organization_id",
        },
      },
    },
  },
};

const FILES = [
  {
    text: `create table public.product_tags (
  product_id uuid not null,
  tag_id uuid not null,
  organization_id uuid not null
);`,
  },
];

describe("blocks.<name>.on entries that inherit from config.recordTypes", () => {
  it("takes the table and id type of a registered record", async () => {
    const tables = await adoptedTablesOf(MODULES, undefined, {
      subjects: SUBJECTS,
    });

    expect(
      tables.some(
        (table) => table.module === "tags" && table.table === "product_tags",
      ),
    ).toBe(true);
    expect(
      await adoptedColumnProblems(
        MODULES,
        FILES,
        ["public"],
        undefined,
        SUBJECTS,
      ),
    ).toEqual([]);
    expect(
      modulePermissionKeys(MODULES, ["tags"], SUBJECTS).map(
        (entry) => entry.action,
      ),
    ).toContain("apply");
  });

  it("still needs a table for a type config.recordTypes doesn't register", async () => {
    await expect(adoptedTablesOf(MODULES)).rejects.toThrow(/needs a table/u);
  });
});

const OWNED: AnyBlocksConfig = {
  profiles: { tables: { profiles: "public.profiles" } },
  trash: {},
};

const text = (name: string): string => SQL_MODULES[name]?.sql ?? "";

// The other tests of this file use only tags, so none has read these modules.
describe("primeAdoption", () => {
  it("reads no module SQL while the blocks own every table", async () => {
    await primeAdoption(OWNED, { "public.customers": "app" });

    expect(hasFacts(text("profiles"))).toBe(false);
    expect(hasFacts(text("trash"))).toBe(false);
    expect(adoptedTables(OWNED, { "public.customers": "app" })).toStrictEqual(
      [],
    );
  });

  it("reads the defaults of the modules over the app's tables only", async () => {
    const own = { "public.profiles": "app" };

    await primeAdoption(OWNED, own);

    expect(hasFacts(text("profiles"))).toBe(true);
    expect(adoptedTables(OWNED, own).map((table) => table.table)).toContain(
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
