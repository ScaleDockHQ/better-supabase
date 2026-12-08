import { describe, expect, it } from "vitest";

import { jsonSchemaChecks } from "../../src/sql/json-schema-checks.ts";
import {
  PG_JSONSCHEMA_DIALECT,
  pgJsonschemaDocument,
} from "../../src/sql/pg-jsonschema.ts";

describe("pgJsonschemaDocument", () => {
  it("lowers a 2020-12 tuple and dependentRequired to draft-07", () => {
    const { schema } = pgJsonschemaDocument(
      {
        $schema: "https://json-schema.org/draft/2020-12/schema",
        type: "object",
        properties: {
          pair: {
            type: "array",
            prefixItems: [{ type: "string" }, { type: "number" }],
            items: false,
          },
        },
        dependentRequired: { card: ["cvc"] },
      },
      "public.items.data",
    );

    expect(schema).toEqual({
      $schema: PG_JSONSCHEMA_DIALECT,
      type: "object",
      properties: {
        pair: {
          type: "array",
          items: [{ type: "string" }, { type: "number" }],
          additionalItems: false,
        },
      },
      dependencies: { card: ["cvc"] },
    });
  });

  it("rewrites unevaluated keywords where no applicator sits next to them", () => {
    const { schema } = pgJsonschemaDocument(
      {
        type: "object",
        properties: {
          meta: {
            type: "object",
            properties: { a: { type: "string" } },
            unevaluatedProperties: false,
          },
          pair: {
            type: "array",
            prefixItems: [{ type: "string" }],
            unevaluatedItems: false,
          },
          open: {
            type: "object",
            additionalProperties: true,
            unevaluatedProperties: false,
          },
        },
      },
      "t.c",
    );

    expect(schema["properties"]).toEqual({
      meta: {
        type: "object",
        properties: { a: { type: "string" } },
        additionalProperties: false,
      },
      pair: {
        type: "array",
        items: [{ type: "string" }],
        additionalItems: false,
      },
      open: { type: "object", additionalProperties: true },
    });
  });

  it("moves a $ref with sibling assertions into an allOf, which draft-07 applies", () => {
    const { schema } = pgJsonschemaDocument(
      {
        $defs: { name: { type: "string" } },
        type: "object",
        properties: {
          a: { $ref: "#/$defs/name", minLength: 2, description: "A" },
          b: { $ref: "#/$defs/name", description: "B" },
        },
      },
      "t.c",
    );

    expect(schema["properties"]).toEqual({
      a: {
        minLength: 2,
        description: "A",
        allOf: [{ $ref: "#/definitions/name" }],
      },
      b: { $ref: "#/definitions/name", description: "B" },
    });
  });

  it("refuses a keyword draft-07 has no form for, with its path", () => {
    expect(() =>
      pgJsonschemaDocument(
        {
          type: "object",
          properties: {
            meta: {
              type: "object",
              properties: { a: { type: "string" } },
              allOf: [{ properties: { b: { type: "string" } } }],
              unevaluatedProperties: false,
            },
          },
        },
        "public.items.data",
      ),
    ).toThrow(
      /public\.items\.data: .*unevaluatedProperties at \/properties\/meta/u,
    );

    for (const keyword of [
      "unevaluatedItems",
      "$dynamicRef",
      "$recursiveRef",
      "minContains",
    ]) {
      expect(() =>
        pgJsonschemaDocument(
          {
            anyOf: [
              { allOf: [{}], [keyword]: keyword === "minContains" ? 1 : "#" },
            ],
          },
          "t.c",
        ),
      ).toThrow(`${keyword} at /anyOf/0`);
    }
  });

  it("does not take a property named like a keyword for the keyword", () => {
    const { schema } = pgJsonschemaDocument(
      {
        type: "object",
        properties: { unevaluatedProperties: { type: "string" } },
      },
      "t.c",
    );

    expect(schema["properties"]).toEqual({
      unevaluatedProperties: { type: "string" },
    });
  });

  it("drops format and reports the ones no pattern checks", () => {
    // What Zod 4 emits for z.object({ to: z.email(), site: z.url() }).
    const { schema, uncheckedFormats } = pgJsonschemaDocument(
      {
        type: "object",
        properties: {
          to: { type: "string", format: "email", pattern: "^[^@]+@[^@]+$" },
          site: { type: "string", format: "uri" },
        },
        required: ["to", "site"],
        additionalProperties: false,
      },
      "t.c",
    );

    expect(schema["properties"]).toEqual({
      to: { type: "string", pattern: "^[^@]+@[^@]+$" },
      site: { type: "string" },
    });
    expect(uncheckedFormats).toEqual([
      { format: "uri", path: "/properties/site" },
    ]);
  });

  it("gives a 2020-12 tuple the document a draft-07 target emits", () => {
    // Zod 4's z.tuple([z.string(), z.number()]) for each target.
    const tuple2020 = {
      $schema: "https://json-schema.org/draft/2020-12/schema",
      type: "array",
      prefixItems: [{ type: "string" }, { type: "number" }],
      items: false,
      minItems: 2,
      maxItems: 2,
    };

    const tuple07 = {
      $schema: "http://json-schema.org/draft-07/schema#",
      type: "array",
      items: [{ type: "string" }, { type: "number" }],
      additionalItems: false,
      minItems: 2,
      maxItems: 2,
    };

    expect(pgJsonschemaDocument(tuple2020, "t.c").schema).toEqual(
      pgJsonschemaDocument(tuple07, "t.c").schema,
    );
  });
});

describe("jsonSchemaChecks", () => {
  it("embeds the draft-07 document and names the formats left unchecked", () => {
    const sql = jsonSchemaChecks([
      {
        table: "public.items",
        column: "data",
        schema: {
          $schema: "https://json-schema.org/draft/2020-12/schema",
          type: "object",
          properties: { site: { type: "string", format: "uri" } },
        },
      },
    ]);

    expect(sql).toContain("http://json-schema.org/draft-07/schema#");
    expect(sql).not.toContain("2020-12");
    expect(sql).not.toContain('"format"');
    expect(sql).toContain(
      '-- public.items.data: format "uri" at /properties/site is not checked',
    );
  });

  it("fails generation for a schema pg_jsonschema would ignore", () => {
    expect(() =>
      jsonSchemaChecks([
        {
          table: "public.items",
          column: "data",
          schema: { anyOf: [{}], unevaluatedProperties: false },
          where: { column: "key", value: "theme" },
        },
      ]),
    ).toThrow(
      /public\.items\.data \(key theme\): .*unevaluatedProperties at \//u,
    );
  });
});
