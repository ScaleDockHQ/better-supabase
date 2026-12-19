import { describe, expect, it } from "vitest";

import type { GeneratorMetadata } from "../../../src/config/generator-metadata.ts";

import {
  compositeFields,
  resolveColumnType,
} from "../../../src/cli/gen/composites.ts";
import { domainIndex } from "../../../src/cli/introspect/domains.ts";

type TypeEntry = GeneratorMetadata["types"][number];

const text: TypeEntry = {
  id: 25,
  name: "text",
  schema: "pg_catalog",
  format: "text",
  enums: [],
  attributes: [],
  comment: null,
  type_relation_id: null,
};

const address: TypeEntry = {
  id: 9001,
  name: "address",
  schema: "public",
  format: "address",
  enums: [],
  attributes: [{ name: "city", type_id: 25 }],
  comment: null,
  type_relation_id: null,
};

describe("resolveColumnType", () => {
  const int4: TypeEntry = { ...text, id: 23, name: "int4", format: "integer" };

  const score: TypeEntry = {
    ...text,
    id: 9002,
    name: "score",
    schema: "public",
    format: "score",
    base_type_id: 23,
  };

  const domains = domainIndex([
    {
      schema: "public",
      name: "score",
      notNull: false,
      checks: ["CHECK ((VALUE >= 0))", "CHECK ((VALUE IS NOT NULL))"],
    },
  ]);

  const column = {
    name: "score",
    udt: "int4",
    format: "int4",
    typeSchema: "pg_catalog",
    isArray: false,
    domain: { schema: "public", name: "score" },
  };

  it("takes not null and CHECK bounds from the column's domain", () => {
    expect(resolveColumnType(column, domains, [int4, score])).toEqual({
      type: "int4",
      array: false,
      notNull: true,
      bounds: { minimum: 0 },
    });
  });

  it("preserves the constraints of an array's element domain", () => {
    expect(
      resolveColumnType(
        { ...column, format: "_int4", isArray: true },
        domains,
        [int4, score, { ...int4, id: 1007, name: "_int4" }],
      ),
    ).toEqual({
      type: "int4",
      array: true,
      notNull: false,
      elementBounds: { minimum: 0 },
      elementNotNull: true,
    });
  });

  it("follows a domain over a domain to its base", () => {
    expect(
      resolveColumnType(
        { ...column, udt: "score", format: "score", typeSchema: "public" },
        domains,
        [int4, score],
      ).type,
    ).toBe("int4");
  });
});

describe("compositeFields", () => {
  it("resolves an attribute of a domain to the base type", () => {
    const city: TypeEntry = {
      ...text,
      id: 9003,
      name: "city_name",
      schema: "public",
      format: "city_name",
      base_type_id: 25,
    };

    const typed = { ...address, attributes: [{ name: "city", type_id: 9003 }] };

    expect(compositeFields([typed, city, text], "public", "address")).toEqual({
      city: { db: "city", type: "text", nullable: true },
    });
  });

  it("reads attributes, and skips a type it has already entered", () => {
    const loop: TypeEntry = {
      ...address,
      attributes: [
        { name: "city", type_id: 25 },
        { name: "self", type_id: 9001 },
      ],
    };

    expect(compositeFields([loop, text], "public", "address")).toEqual({
      city: { db: "city", type: "text", nullable: true },
      self: { db: "self", type: "address", nullable: true },
    });
  });
});
