import { describe, expect, it } from "vitest";

import { fieldValueItems } from "../../../src/blocks/custom-fields/index.ts";

describe("fieldValueItems", () => {
  const mapping = {
    entity: "deal",
    keyColumn: "Deal ID",
    columns: { Region: "region", Seats: "seats" },
  } as const;

  it("makes one field_value item per mapped cell", () => {
    const items = fieldValueItems(
      [
        { "Deal ID": "D-1", Region: "EMEA", Seats: 12, Name: "Ignored" },
        { "Deal ID": "D-2", Region: "APAC", Seats: "" },
      ],
      mapping,
    );

    expect(items).toEqual([
      {
        key: "D-1/region",
        data: {
          field: "region",
          value: "EMEA",
          subject: { entity: "deal", key: "D-1" },
        },
      },
      {
        key: "D-1/seats",
        data: {
          field: "seats",
          value: 12,
          subject: { entity: "deal", key: "D-1" },
        },
      },
      {
        key: "D-2/region",
        data: {
          field: "region",
          value: "APAC",
          subject: { entity: "deal", key: "D-2" },
        },
      },
    ]);
  });

  it("skips a row without a record key and carries the key scope", () => {
    const items = fieldValueItems(
      [
        { "Deal ID": "", Region: "EMEA" },
        { "Deal ID": null, Region: "EMEA" },
        { Region: "EMEA" },
        { "Deal ID": "D-3", Region: "LATAM" },
      ],
      { ...mapping, scope: "acme" },
    );

    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({ key: "D-3/region", scope: "acme" });
  });
});
