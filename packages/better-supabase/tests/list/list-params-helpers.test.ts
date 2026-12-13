import { describe, expect, it } from "vitest";

import {
  MAX_FILTER_PARAM,
  UNSET,
  all,
  countsOf,
  facetSchema,
  filterParser,
  listParser,
} from "../../src/list/list-params.ts";

describe("countsOf", () => {
  it("starts every allowed value at zero and counts unset rows apart", () => {
    const facet = {
      key: "status",
      column: "status",
      nullable: true,
      values: ["open", "closed"],
    };

    expect(
      countsOf(facet, [
        { status: "open", _count: 3 },
        { status: null, _count: 2 },
        { status: undefined },
      ]),
    ).toEqual({ open: 3, closed: 0, [UNSET]: 2 });
    expect(countsOf({ key: "k", column: "k", nullable: false }, [])).toEqual(
      {},
    );
  });
});

describe("facetSchema", () => {
  it("lists the values and the unset marker only for a nullable enum", () => {
    expect(
      facetSchema({ key: "s", column: "s", nullable: true, values: ["a"] }),
    ).toMatchObject({ items: { type: "string", enum: ["a", UNSET] } });
    expect(
      facetSchema({ key: "s", column: "s", nullable: false, values: ["a"] }),
    ).toMatchObject({ items: { enum: ["a"] } });
    expect(
      facetSchema({ key: "s", column: "s", nullable: false }),
    ).toMatchObject({ items: { type: "string" } });
  });
});

describe("filterParser", () => {
  it("refuses an oversized, undecodable or non-group value", () => {
    expect(filterParser.parse("x".repeat(MAX_FILTER_PARAM + 1))).toBeNull();
    expect(filterParser.parse("not a filter")).toBeNull();
  });
});

describe("listParser", () => {
  it("keeps a facet value with a comma whole through a round trip", () => {
    const values = ["Acme, Inc.", "a\\b", "plain"];
    const text = listParser.serialize(values);

    expect(listParser.parse(text)).toEqual(values);
    expect(all([text, "other"])).toEqual([...values, "other"]);
  });

  it("still splits plain comma-joined and repeated values", () => {
    expect(all("open, closed")).toEqual(["open", "closed"]);
    expect(all(["open", "closed,won"])).toEqual(["open", "closed", "won"]);
  });
});

describe("countsOf with keys an object inherits", () => {
  it("counts values named like Object.prototype members", () => {
    const facet = { key: "tag", column: "tag", nullable: false };

    const counts = countsOf(facet, [
      { tag: "__proto__", _count: 2 },
      { tag: "constructor", _count: 3 },
      { tag: "toString", _count: 1 },
    ]);

    expect(Object.entries(counts)).toEqual([
      ["__proto__", 2],
      ["constructor", 3],
      ["toString", 1],
    ]);
  });
});
