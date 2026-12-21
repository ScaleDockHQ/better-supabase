import { describe, expect, it } from "vitest";

import { unguardedFieldWrites } from "../../../src/cli/doctor/custom-field-writes.ts";

const SUBJECTS = {
  expense: { table: "public.expenses", idType: "uuid" },
  product: {
    table: "public.products",
    idType: "uuid",
    permissions: { write: "product.update" },
  },
};

const INSTALLED = ["subjects", "custom-fields"];
const INSTANCES = [["custom-fields", "custom-fields"]] as const;

describe("BS742", () => {
  it("names each record type whose field values no check covers", () => {
    const found = unguardedFieldWrites(
      { subjects: SUBJECTS },
      INSTALLED,
      INSTANCES,
    );

    expect(found.map((finding) => finding.target)).toEqual([
      "blocks.custom-fields.options.valueWrite.expense",
    ]);
    expect(found[0]?.message).toContain(
      'valueWrite: { expense: "expense.update" }',
    );
  });

  it("is quiet once valueWrite maps the type or every other type", () => {
    for (const valueWrite of [
      { expense: "expense.update" },
      { "*": "custom_fields.manage" },
    ]) {
      expect(
        unguardedFieldWrites(
          {
            subjects: SUBJECTS,
            modules: { "custom-fields": { options: { valueWrite } } },
          },
          INSTALLED,
          INSTANCES,
        ),
      ).toEqual([]);
    }
  });

  it("counts a registered write action only with the subjects block", () => {
    expect(
      unguardedFieldWrites(
        { subjects: SUBJECTS },
        ["custom-fields"],
        INSTANCES,
      ).map((finding) => finding.target),
    ).toEqual([
      "blocks.custom-fields.options.valueWrite.expense",
      "blocks.custom-fields.options.valueWrite.product",
    ]);
  });
});
