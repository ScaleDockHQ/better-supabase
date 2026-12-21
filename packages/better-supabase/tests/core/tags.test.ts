import { describe, expect, it, vi } from "vitest";

import { cacheTagsOf, tagCache, tagFor } from "../../src/core/tags.ts";
import { recordTags, tableTags } from "../../src/server/cache-tags.ts";

describe("tagFor", () => {
  it("names table, row, tenant and tenant-scoped row tags", () => {
    expect(tagFor("notes")).toBe("bsb:notes");
    expect(tagFor("notes", 7)).toBe("bsb:notes:7");
    expect(tagFor("notes", undefined, { tenant: "acme" })).toBe(
      "bsb:notes@acme",
    );
    expect(tagFor("notes", 7, { tenant: "acme" })).toBe("bsb:notes@acme:7");
    expect(tagFor("notes", "a", { tenant: "*" })).toBe("bsb:notes@*:a");
  });
});

describe("recordTags", () => {
  it("scopes row reads to the tenant and wildcard without the global row tag", () => {
    expect(recordTags("notes", "7", {})).toEqual(["bsb:notes:7"]);
    expect(recordTags("notes", "7", { tenant: "acme" })).toEqual([
      "bsb:notes@acme:7",
      "bsb:notes@*:7",
    ]);
    expect(recordTags("notes", "7", { tenant: "*" })).toEqual([
      "bsb:notes:7",
      "bsb:notes@*:7",
    ]);
  });

  it("isolates identical ids across tenants while invalidating on tenant-less and id-less writes", () => {
    const t1Read = new Set([
      ...tableTags("customers", { tenant: "t1" }),
      ...recordTags("customers", "42", { tenant: "t1" }),
    ]);

    const t2Read = new Set([
      ...tableTags("customers", { tenant: "t2" }),
      ...recordTags("customers", "42", { tenant: "t2" }),
    ]);

    const globalRead = new Set([
      ...tableTags("customers", {}),
      ...recordTags("customers", "42", {}),
    ]);

    const t1Write = cacheTagsOf({
      table: "customers",
      tables: ["customers"],
      ids: ["42"],
      tenant: "t1",
    });

    expect(t1Write.some((tag) => t1Read.has(tag))).toBe(true);
    expect(t1Write.some((tag) => t2Read.has(tag))).toBe(false);
    expect(t1Write.some((tag) => globalRead.has(tag))).toBe(true);

    const tenantlessWrite = cacheTagsOf({
      table: "customers",
      tables: ["customers"],
      ids: ["42"],
    });

    expect(tenantlessWrite.some((tag) => t1Read.has(tag))).toBe(true);
    expect(tenantlessWrite.some((tag) => t2Read.has(tag))).toBe(true);
    expect(tenantlessWrite.some((tag) => globalRead.has(tag))).toBe(true);

    const idlessT1Write = cacheTagsOf({
      table: "customers",
      tables: ["customers"],
      ids: [],
      tenant: "t1",
    });

    expect(idlessT1Write.some((tag) => t1Read.has(tag))).toBe(true);
    expect(idlessT1Write.some((tag) => t2Read.has(tag))).toBe(false);
    expect(idlessT1Write.some((tag) => globalRead.has(tag))).toBe(true);
  });
});

describe("cacheTagsOf", () => {
  it("covers every table, the tenant and global plus scoped tags for each changed row", () => {
    expect(
      cacheTagsOf({
        table: "notes",
        tables: ["notes", "projects"],
        ids: ["a"],
        tenant: "acme",
      }),
    ).toEqual([
      "bsb:notes",
      "bsb:notes@acme",
      "bsb:projects",
      "bsb:projects@acme",
      "bsb:notes:a",
      "bsb:notes@acme:a",
    ]);
    expect(
      cacheTagsOf({ table: "notes", tables: ["notes"], ids: ["a"] }),
    ).toEqual(["bsb:notes", "bsb:notes@*", "bsb:notes:a", "bsb:notes@*:a"]);
    expect(cacheTagsOf({ table: "notes", tables: ["notes"], ids: [] })).toEqual(
      ["bsb:notes", "bsb:notes@*"],
    );
  });
});

describe("tagCache", () => {
  it("hands the tags to invalidate", async () => {
    const invalidate = vi.fn();
    const adapter = tagCache(invalidate, "cdn");

    expect(adapter.name).toBe("cdn");

    await adapter.invalidate({ table: "notes", tables: ["notes"], ids: ["1"] });

    expect(invalidate).toHaveBeenCalledWith([
      "bsb:notes",
      "bsb:notes@*",
      "bsb:notes:1",
      "bsb:notes@*:1",
    ]);
  });
});
