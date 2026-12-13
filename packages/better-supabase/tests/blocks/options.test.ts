import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import {
  blockOptions,
  option,
  optionsJsonSchema,
} from "../../src/blocks/options.ts";

type Options = {
  readonly patch?: boolean;
  readonly idType?: "uuid" | "bigint";
};

const schema = blockOptions<Options>({
  patch: option.boolean(),
  idType: option.string<"uuid" | "bigint">({ default: "uuid" }),
});

const validate = (value: unknown) => schema["~standard"].validate(value);

describe("removed options", () => {
  it("calls an extraColumns option unknown", () => {
    for (const key of ["extraColumns", "lineExtraColumns"]) {
      expect(validate({ [key]: { region: "text" } })).toEqual({
        issues: [{ message: `Unknown option "${key}"`, path: [key] }],
      });
    }
  });

  it("calls any other key unknown", () => {
    expect(validate({ region: 1 })).toEqual({
      issues: [{ message: 'Unknown option "region"', path: ["region"] }],
    });
  });

  it("writes the option kinds into the JSON Schema", () => {
    expect(optionsJsonSchema(schema)).toMatchObject({
      properties: {
        patch: { type: "boolean" },
        idType: { type: "string", default: "uuid" },
      },
    });
  });
});

describe("blockOptions", () => {
  it("refuses options that are not an object", async () => {
    expect(await schema["~standard"].validate("all")).toEqual({
      issues: [{ message: "Expected an object" }],
    });
  });
});

// The options registry reaches every block's options from the root entry, so
// an options file that imports a client or an SQL builder puts it in every
// app's type check (ADR 1290, the readSets rows of 2026-12-12 and 13).
const LIGHT_IMPORTS = new Set([
  "../options.ts",
  "./option-types.ts",
  "../quota.ts",
  "../feed-options.ts",
]);

describe("block options files", () => {
  it("import only the option helpers and leaf type files", () => {
    const dir = join(import.meta.dirname, "../../src/blocks");

    const heavy = readdirSync(dir, { withFileTypes: true })
      .filter((entry) => entry.isDirectory())
      .flatMap((entry) => {
        let source: string;

        try {
          source = readFileSync(join(dir, entry.name, "options.ts"), "utf-8");
        } catch {
          return [];
        }

        return [...source.matchAll(/^import[^;]*from "([^"]+)";/gmu)]
          .map((match) => match[1] ?? "")
          .filter((path) => !LIGHT_IMPORTS.has(path))
          .map((path) => `${entry.name}/options.ts: ${path}`);
      });

    expect(heavy).toEqual([]);
  });
});
