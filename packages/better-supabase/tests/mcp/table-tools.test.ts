import { describe, expect, it } from "vitest";

import { defaultOperations } from "../../src/mcp/table-tools.ts";

describe("defaultOperations", () => {
  it("reads by default and leaves all to the resource", () => {
    expect(defaultOperations("read", false)).toEqual(["list", "get"]);
    expect(defaultOperations("all", false)).toBeUndefined();
    expect(defaultOperations("all", true)).toBeUndefined();
  });

  it("keeps a chosen list for tables and only its reads for views", () => {
    const chosen = ["list", "get", "create", "delete"] as const;

    expect(defaultOperations(chosen, false)).toEqual(chosen);
    expect(defaultOperations(chosen, true)).toEqual(["list", "get"]);
  });
});
