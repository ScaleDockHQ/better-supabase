import { describe, expect, it } from "vitest";

import { contractInputSchema } from "../../src/blocks/contracts/schemas.ts";
import { entitySchema } from "../../src/blocks/entity-schema.ts";
import { entityWireSchema } from "../../src/blocks/entity-wire.ts";

const wire = entityWireSchema(contractInputSchema);

const run = async (value: unknown) => wire["~standard"].validate(value);

describe("entityWireSchema", () => {
  it("turns ISO strings into Temporal values and integer strings into bigints", async () => {
    const result = await run({
      title: "Support",
      startsOn: "2027-01-01",
      value: { amount: "120000", currency: "EUR" },
      extra: "dropped",
    });

    expect(result.issues).toBeUndefined();

    const value = "value" in result ? result.value : undefined;

    expect(value?.startsOn?.toString()).toBe("2027-01-01");
    expect(value?.value).toStrictEqual({ amount: 120_000n, currency: "EUR" });
    expect(value).not.toHaveProperty("extra");
  });

  it("names a string that is no ISO date at its path", async () => {
    const result = await run({ title: "Support", startsOn: "tomorrow" });

    expect(result.issues).toStrictEqual([
      { message: "Expected an ISO 8601 date", path: ["startsOn"] },
    ]);
  });

  it("leaves the checks of the typed schema to it", async () => {
    const result = await run({ startsOn: "2027-01-01" });

    expect(result.issues?.map((issue) => issue.path)).toStrictEqual([
      ["title"],
    ]);

    expect((await run("not an object")).issues).toHaveLength(1);
  });

  it("decodes instants, date-times, arrays and nested objects", async () => {
    const schema = entityWireSchema(
      entitySchema<{
        at: Temporal.Instant;
        local: Temporal.PlainDateTime;
        days: Temporal.PlainDate[];
        counts: bigint[];
        nested: { since: Temporal.PlainDate } | null;
      }>({
        fields: {
          at: { kind: "instant" },
          local: { kind: "plainDateTime" },
          days: { kind: "plainDate", array: true },
          counts: { kind: "bigint", array: true },
          nested: {
            kind: "object",
            nullable: true,
            fields: { since: { kind: "plainDate" } },
          },
        },
      }),
    );

    const result = await schema["~standard"].validate({
      at: "2027-01-01T10:00:00Z",
      local: "2027-01-01T10:00",
      days: ["2027-01-02"],
      counts: [3, "4"],
      nested: null,
    });

    expect(result.issues).toBeUndefined();

    const value = "value" in result ? result.value : undefined;

    expect(value?.at.toString()).toBe("2027-01-01T10:00:00Z");
    expect(value?.local.toString()).toBe("2027-01-01T10:00:00");
    expect(value?.days.map(String)).toStrictEqual(["2027-01-02"]);
    expect(value?.counts).toStrictEqual([3n, 4n]);

    const bad = await schema["~standard"].validate({
      at: "soon",
      local: "later",
      days: [],
      counts: [],
      nested: null,
    });

    expect(bad.issues?.map((issue) => issue.path)).toStrictEqual([
      ["at"],
      ["local"],
    ]);
  });

  it("describes the JSON form with the typed schema's JSON Schema", () => {
    const json = wire["~standard"].jsonSchema.input({
      target: "draft-2020-12",
    });

    expect(json["properties"]).toMatchObject({
      startsOn: { type: "string", format: "date" },
    });
  });
});

describe("entityWireSchema on values it leaves alone", () => {
  it("passes non-string Temporal values, unsafe numbers and plain fields to the schema", async () => {
    const schema = entityWireSchema(
      entitySchema<{ on?: Temporal.PlainDate; n?: bigint; tag?: string }>({
        fields: {
          on: { kind: "plainDate", optional: true },
          n: { kind: "bigint", optional: true },
          tag: { kind: "string", optional: true },
        },
      }),
    );

    const typed = Temporal.PlainDate.from("2027-02-03");

    const kept = await schema["~standard"].validate({ on: typed, tag: "x" });

    expect("value" in kept ? kept.value.on : undefined).toBe(typed);

    const refused = await schema["~standard"].validate({ on: 5, n: 1.5 });

    expect(refused.issues?.map((issue) => issue.path)).toStrictEqual([
      ["on"],
      ["n"],
    ]);

    const nulls = await schema["~standard"].validate({ on: undefined });

    expect(nulls.issues).toHaveLength(1);
  });
});
