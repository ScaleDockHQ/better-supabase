import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import {
  CUSTOM_FIELD_WRITE_RULES,
  unguardedFieldWrites,
} from "../../../src/cli/doctor/custom-field-writes.ts";
import { resolveConfig } from "../../../src/config/index.ts";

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

  it("reads a named entry under its own name and skips other blocks", () => {
    expect(
      unguardedFieldWrites({ subjects: SUBJECTS }, INSTALLED, [
        ["fields", "custom-fields"],
        ["labels", "tags"],
      ]).map((finding) => finding.target),
    ).toEqual(["blocks.fields.options.valueWrite.expense"]);
  });

  it("reports an entry whose valueWrite can't be read", () => {
    const found = unguardedFieldWrites(
      {
        subjects: SUBJECTS,
        modules: { "custom-fields": { options: { valueWrite: "all" } } },
      },
      INSTALLED,
      INSTANCES,
    );

    expect(found).toEqual([
      {
        message: expect.stringContaining(
          "blocks.custom-fields could not be rendered",
        ),
        target: "blocks.custom-fields.options.valueWrite",
      },
    ]);
  });

  it("runs as a doctor rule only when a custom-fields entry is configured", async () => {
    const check = async (
      blocks: NonNullable<Parameters<typeof resolveConfig>[0]["blocks"]>,
    ) => {
      // SAFETY: the rule reads only `config` and the layout built from it.
      const context = {
        config: resolveConfig(
          { recordTypes: { expense: SUBJECTS.expense }, blocks },
          "/project",
        ),
      } as unknown as DoctorContext;

      const found = await CUSTOM_FIELD_WRITE_RULES[0]!.check(context);

      return found.map((finding) => finding.target);
    };

    await expect(check({ subjects: {} })).resolves.toEqual([]);
    await expect(check({ subjects: {}, "custom-fields": {} })).resolves.toEqual(
      ["blocks.custom-fields.options.valueWrite.expense"],
    );
  });
});
