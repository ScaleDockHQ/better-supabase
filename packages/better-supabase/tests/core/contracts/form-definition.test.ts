import { describe, expect, it } from "vitest";

import type { FormField } from "../../../src/core/contracts/form-definition.ts";

import {
  conditionSchema,
  FORM_AUTOCOMPLETE_PATTERN,
  FORM_DEFINITION_SCHEMA,
  FORM_FIELD_TYPES,
  FORM_FORMAT_PATTERNS,
  FORM_SCHEMA_DIALECT,
  fieldSchema,
  formDefinitionProblems,
  formSchema,
  isFormDefinition,
} from "../../../src/core/contracts/form-definition.ts";
import { SIGNUP } from "../../blocks/forms/fixtures.ts";

const requiredWhen = (condition: unknown, key: string) => ({
  if: condition,
  // oxlint-disable-next-line unicorn/no-thenable -- the JSON Schema keyword
  then: { required: [key] },
});

describe("fieldSchema", () => {
  it("maps every field type", () => {
    const options = [{ value: "a", label: "A" }];

    const schemas = Object.fromEntries(
      FORM_FIELD_TYPES.map((type) => [
        type,
        fieldSchema({ key: "k", label: "K", type, options }),
      ]),
    );

    expect(schemas).toEqual({
      text: { type: "string", maxLength: 500, title: "K" },
      textarea: { type: "string", maxLength: 10_000, title: "K" },
      email: {
        type: "string",
        format: "email",
        pattern: FORM_FORMAT_PATTERNS.email,
        maxLength: 320,
        title: "K",
      },
      url: {
        type: "string",
        format: "uri",
        pattern: FORM_FORMAT_PATTERNS.uri,
        maxLength: 2000,
        title: "K",
      },
      number: { type: "number", title: "K" },
      integer: { type: "integer", title: "K" },
      date: {
        type: "string",
        format: "date",
        pattern: FORM_FORMAT_PATTERNS.date,
        title: "K",
      },
      bool: { type: "boolean", title: "K" },
      consent: { type: "boolean", const: true, title: "K" },
      option: { type: "string", enum: ["a"], title: "K" },
      multi: {
        type: "array",
        items: { type: "string", enum: ["a"] },
        uniqueItems: true,
        title: "K",
      },
      json: { title: "K" },
      nps: { type: "integer", minimum: 0, maximum: 10, title: "K" },
      scale: { type: "integer", minimum: 1, maximum: 5, title: "K" },
      matrix: {
        type: "object",
        properties: {},
        additionalProperties: false,
        title: "K",
      },
    });
  });

  it("bounds a scale by min and max", () => {
    expect(
      fieldSchema({ key: "k", label: "K", type: "scale", min: 0, max: 10 }),
    ).toMatchObject({ type: "integer", minimum: 0, maximum: 10 });
  });

  it("answers a matrix field with one column per row, every row when required", () => {
    const rows = [
      { value: "food", label: "Food" },
      { value: "staff", label: "Staff" },
    ];

    const options = [
      { value: "good", label: "Good" },
      { value: "bad", label: "Bad" },
    ];

    const columns = { type: "string", enum: ["good", "bad"] };

    expect(
      fieldSchema({ key: "k", label: "K", type: "matrix", rows, options }),
    ).toEqual({
      type: "object",
      properties: { food: columns, staff: columns },
      additionalProperties: false,
      title: "K",
    });

    expect(
      fieldSchema({
        key: "k",
        label: "K",
        type: "matrix",
        rows,
        options,
        required: true,
      }),
    ).toMatchObject({ required: ["food", "staff"] });
  });

  it("gives a required field a floor so an empty answer fails", () => {
    expect(
      fieldSchema({ key: "k", label: "K", type: "text", required: true }),
    ).toMatchObject({ minLength: 1 });
    expect(
      fieldSchema({
        key: "k",
        label: "K",
        type: "text",
        required: true,
        minLength: 3,
        maxLength: 9,
      }),
    ).toMatchObject({ minLength: 3, maxLength: 9 });
    expect(
      fieldSchema({
        key: "k",
        label: "K",
        type: "multi",
        required: true,
        options: [],
      }),
    ).toMatchObject({ minItems: 1 });
  });

  it("keeps help as the description", () => {
    expect(
      fieldSchema({ key: "k", type: "bool", label: "K", help: "Why" }),
    ).toEqual({ type: "boolean", title: "K", description: "Why" });
  });

  it("throws for a customField that publishing has not resolved", () => {
    expect(() => fieldSchema({ key: "k", customField: "d1" })).toThrow(
      /customField/,
    );
  });
});

describe("formSchema", () => {
  it("declares the draft-07 dialect and closes the object", () => {
    const schema = formSchema(SIGNUP);

    expect(schema).toMatchObject({
      $schema: FORM_SCHEMA_DIALECT,
      type: "object",
      additionalProperties: false,
      required: ["name", "email"],
    });
  });

  it("requires conditional fields through if and then", () => {
    expect(formSchema(SIGNUP)["allOf"]).toEqual([
      requiredWhen(
        conditionSchema({ field: "plan", equals: "team" }),
        "company",
      ),
      requiredWhen(conditionSchema({ field: "plan", in: ["team"] }), "seats"),
      requiredWhen(conditionSchema({ field: "plan", in: ["team"] }), "terms"),
    ]);

    const both = formSchema({
      steps: [
        { key: "a", fields: [{ key: "x", label: "X", type: "bool" }] },
        {
          key: "b",
          showIf: { field: "x", equals: true },
          fields: [
            {
              key: "y",
              label: "Y",
              type: "text",
              required: true,
              showIf: { field: "x", filled: true },
            },
          ],
        },
      ],
    });

    expect(both["allOf"]).toEqual([
      requiredWhen(
        {
          allOf: [
            conditionSchema({ field: "x", equals: true }),
            conditionSchema({ field: "x", filled: true }),
          ],
        },
        "y",
      ),
    ]);
    expect(both).not.toHaveProperty("required");
  });

  it("writes a filled condition as not empty", () => {
    expect(conditionSchema({ field: "x", filled: true })).toEqual({
      properties: { x: { not: { enum: [null, "", []] } } },
      required: ["x"],
    });
  });
});

describe("definition checks", () => {
  it("recognizes the outline of a definition", () => {
    expect(isFormDefinition(SIGNUP)).toBe(true);

    for (const bad of [
      null,
      [],
      {},
      { steps: [1] },
      { steps: [{ key: 1, fields: [] }] },
    ]) {
      expect(isFormDefinition(bad)).toBe(false);
    }

    expect(
      isFormDefinition({ steps: [{ key: "a", fields: [{ label: "x" }] }] }),
    ).toBe(false);
  });

  it("finds what the shape can't say", () => {
    expect(formDefinitionProblems(SIGNUP)).toEqual([]);
    expect(
      formDefinitionProblems({
        steps: [
          {
            key: "a",
            showIf: { field: "later", filled: true },
            // SAFETY: a stored definition can lack the label the type requires.
            fields: [{ key: "x" } as unknown as FormField],
          },
          {
            key: "a",
            fields: [
              {
                key: "x",
                label: "X",
                type: "text",
                showIf: { field: "nope", equals: 1 },
              },
              { key: "o", label: "O", type: "option" },
              { key: "c", customField: "d1" },
              { key: "m", customField: "d2", type: "multi" },
            ],
          },
        ],
      }),
    ).toEqual([
      "step a: showIf names later, which isn't an earlier field",
      "field x needs a label and a type, or a customField",
      "step a is listed twice",
      "field x is listed twice",
      "field x: showIf names nope, which isn't an earlier field",
      "field o needs options",
    ]);
  });

  it("accepts a correct answer every scored type takes", () => {
    const options = [
      { value: "a", label: "A" },
      { value: "b", label: "B" },
    ];

    expect(
      formDefinitionProblems({
        scoring: { passMark: 60 },
        steps: [
          {
            key: "quiz",
            fields: [
              { key: "t", label: "T", type: "text", correct: "Paris" },
              { key: "ta", label: "T", type: "textarea", correct: "x" },
              { key: "e", label: "E", type: "email", correct: "a@b.c" },
              { key: "u", label: "U", type: "url", correct: "https://x" },
              { key: "d", label: "D", type: "date", correct: "2026-01-01" },
              { key: "n", label: "N", type: "number", correct: 1.5 },
              { key: "i", label: "I", type: "integer", correct: 4, points: 2 },
              { key: "b", label: "B", type: "bool", correct: false },
              { key: "o", label: "O", type: "option", options, correct: "a" },
              {
                key: "m",
                label: "M",
                type: "multi",
                options,
                correct: ["b", "a"],
              },
              { key: "c", customField: "d1", correct: "anything" },
            ],
          },
        ],
      }),
    ).toEqual([]);
  });

  it("refuses correct answers and points a field can't take", () => {
    const options = [{ value: "a", label: "A" }];

    expect(
      formDefinitionProblems({
        scoring: {},
        steps: [
          {
            key: "quiz",
            fields: [
              { key: "p", label: "P", type: "text", points: 2 },
              { key: "z", label: "Z", type: "text", correct: null },
              { key: "s", label: "S", type: "nps", correct: 9 },
              { key: "j", label: "J", type: "json", correct: {} },
              { key: "k", label: "K", type: "consent", correct: true },
              { key: "t", label: "T", type: "text", correct: 1 },
              { key: "n", label: "N", type: "number", correct: "1" },
              { key: "i", label: "I", type: "integer", correct: 1.5 },
              { key: "b", label: "B", type: "bool", correct: "yes" },
              { key: "o", label: "O", type: "option", options, correct: "b" },
              { key: "m", label: "M", type: "multi", options, correct: [] },
              { key: "m2", label: "M", type: "multi", options, correct: "a" },
            ],
          },
        ],
      }),
    ).toEqual([
      "field p: points need a correct answer",
      "field z: correct can't be null",
      "field s: a nps field can't have a correct answer",
      "field j: a json field can't have a correct answer",
      "field k: a consent field can't have a correct answer",
      "field t: correct isn't an answer the field takes",
      "field n: correct isn't an answer the field takes",
      "field i: correct isn't an answer the field takes",
      "field b: correct isn't an answer the field takes",
      "field o: correct isn't an answer the field takes",
      "field m: correct isn't an answer the field takes",
      "field m2: correct isn't an answer the field takes",
    ]);
  });

  it("scores a scale within its bounds and never a matrix", () => {
    expect(
      formDefinitionProblems({
        scoring: {},
        steps: [
          {
            key: "quiz",
            fields: [
              { key: "a", label: "A", type: "scale", correct: 4 },
              { key: "b", label: "B", type: "scale", max: 10, correct: 7 },
              { key: "c", label: "C", type: "scale", correct: 6 },
              { key: "d", label: "D", type: "scale", correct: 2.5 },
              { key: "e", label: "E", type: "scale", correct: "3" },
              {
                key: "m",
                label: "M",
                type: "matrix",
                rows: [{ value: "r", label: "R" }],
                options: [{ value: "c", label: "C" }],
                correct: {},
              },
            ],
          },
        ],
      }),
    ).toEqual([
      "field c: correct isn't an answer the field takes",
      "field d: correct isn't an answer the field takes",
      "field e: correct isn't an answer the field takes",
      "field m: a matrix field can't have a correct answer",
    ]);
  });

  it("needs rows and options for a matrix and a scale that spans a range", () => {
    expect(
      formDefinitionProblems({
        steps: [
          {
            key: "a",
            fields: [
              { key: "m1", label: "M", type: "matrix" },
              {
                key: "m2",
                label: "M",
                type: "matrix",
                rows: [{ value: "r", label: "R" }],
              },
              { key: "s1", label: "S", type: "scale", min: 5, max: 5 },
              { key: "s2", label: "S", type: "scale", min: 7 },
              { key: "s3", label: "S", type: "scale", min: 2, max: 4 },
            ],
          },
        ],
      }),
    ).toEqual([
      "field m1 needs rows and options",
      "field m2 needs rows and options",
      "field s1: min must be below max",
      "field s2: min must be below max",
    ]);
  });

  it("allows a time limit in the definition's shape only", () => {
    expect(FORM_DEFINITION_SCHEMA).toMatchObject({
      properties: {
        timeLimit: { type: "integer", minimum: 10, maximum: 86_400 },
      },
    });
  });

  it("needs a correct answer for scoring", () => {
    expect(
      formDefinitionProblems({
        scoring: { passMark: 50 },
        steps: [{ key: "a", fields: [{ key: "x", label: "X", type: "nps" }] }],
      }),
    ).toEqual(["scoring needs a field with a correct answer"]);
  });
});

describe("FORM_FORMAT_PATTERNS", () => {
  it("checks each format a field sets, as the database does", () => {
    const matches = (
      format: keyof typeof FORM_FORMAT_PATTERNS,
      value: string,
    ) => new RegExp(FORM_FORMAT_PATTERNS[format], "u").test(value);

    expect(matches("email", "o'neil@example.com")).toBe(true);
    expect(matches("email", "no-at-sign")).toBe(false);
    expect(matches("date", "2024-02-29")).toBe(true);
    expect(matches("date", "2023-02-29")).toBe(false);
    expect(matches("date", "2026-04-31")).toBe(false);
    expect(matches("uri", "https://example.com")).toBe(true);
    expect(matches("uri", "example.com")).toBe(false);
  });
});

describe("form field labels and autocomplete", () => {
  const validates = (field: Record<string, unknown>): boolean => {
    const pattern = new RegExp(FORM_AUTOCOMPLETE_PATTERN);

    return typeof field["autocomplete"] === "string"
      ? pattern.test(field["autocomplete"])
      : true;
  };

  it("takes HTML autofill tokens and refuses others", () => {
    expect(validates({ autocomplete: "email" })).toBe(true);
    expect(validates({ autocomplete: "section-a shipping postal-code" })).toBe(
      true,
    );
    expect(validates({ autocomplete: "work tel webauthn" })).toBe(true);
    expect(validates({ autocomplete: "off" })).toBe(true);
    expect(validates({ autocomplete: "e-mail" })).toBe(false);
    expect(validates({ autocomplete: "shipping" })).toBe(false);
  });

  it("requires a label or a custom field in the definition schema", () => {
    const steps = FORM_DEFINITION_SCHEMA["properties"];

    expect(JSON.stringify(steps)).toContain(
      '"anyOf":[{"required":["label"]},{"required":["customField"]}]',
    );
  });
});
