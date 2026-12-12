import { describe, expect, it } from "vitest";

import { resolveConfig } from "../../src/config/index.ts";

const resolve = (column: unknown, extra: Record<string, unknown> = {}) =>
  resolveConfig(
    {
      appTables: { products: { columns: { name: column, ...extra } } },
      // SAFETY: the tests pass malformed options on purpose to reach the validation.
    } as never,
    "/app",
  );

const refused = (column: unknown): string => {
  try {
    resolve(column);
  } catch (error) {
    return error instanceof Error ? error.message : String(error);
  }

  return "";
};

describe("appTables translatable columns", () => {
  it("keeps a translatable jsonb column and canonical locales", () => {
    const resolved = resolve({
      type: "jsonb",
      translatable: true,
      locales: ["en", "nl-be"],
      default: "'{}'",
    });

    expect(resolved.appTables["products"]?.columns?.["name"]).toMatchObject({
      translatable: true,
      locales: ["en", "nl-BE"],
    });
  });

  it("keeps translatable: false as it is", () => {
    expect(
      resolve({ type: "jsonb", translatable: false }).appTables["products"]
        ?.columns?.["name"],
    ).toMatchObject({ translatable: false });
  });

  it("refuses a bad value, a list without translatable and a wrong type", () => {
    expect(refused({ type: "jsonb", translatable: "yes" })).toContain(
      "translatable must be true or false",
    );
    expect(refused({ type: "jsonb", locales: ["en"] })).toContain(
      "set translatable: true",
    );
    expect(refused({ type: "text", translatable: true })).toContain(
      'set type: "jsonb"',
    );
  });

  it("refuses keys that don't fit a map of texts", () => {
    expect(
      refused({ type: "jsonb", translatable: true, unique: true }),
    ).toContain("can't set unique");
    expect(
      refused({ type: "jsonb", translatable: true, default: "'[]'" }),
    ).toContain("can't set default other than '{}'");
    expect(
      refused({ type: "jsonb", translatable: true, encrypted: true }),
    ).toContain("can't set encrypted");
  });

  it("refuses malformed, empty and repeated locales", () => {
    const base = { type: "jsonb", translatable: true };

    expect(refused({ ...base, locales: [] })).toContain("non-empty list");
    expect(refused({ ...base, locales: "en" })).toContain("non-empty list");
    expect(refused({ ...base, locales: ["en", 7] })).toContain(
      "is not a BCP 47 language tag",
    );
    expect(refused({ ...base, locales: ["not a tag"] })).toContain(
      "is not a BCP 47 language tag",
    );
    expect(refused({ ...base, locales: ["en", "EN"] })).toContain(
      "lists a locale twice",
    );
  });
});
