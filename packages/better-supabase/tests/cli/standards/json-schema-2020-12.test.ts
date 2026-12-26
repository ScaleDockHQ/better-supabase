import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { readdir, readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

import { formatReport } from "../../../src/cli/doctor/format.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import {
  parseToml,
  makeSupabaseConfig,
} from "../../../src/cli/supabase-config.ts";
import { CONFIG_SCHEMA_URL, resolveConfig } from "../../../src/config/index.ts";
import { SPEC_PINS } from "../../../src/index.ts";
import {
  getJsonFixture,
  snapshotFixture as fixture,
} from "../fixtures/library.ts";
import { metaSchema2020, problems } from "./validator.ts";

const DIALECT = "https://json-schema.org/draft/2020-12/schema";

const shipped = new URL(
  "./",
  import.meta.resolve("better-supabase/schemas/config-v1.json"),
);

async function shippedSchemas(): Promise<Map<string, Record<string, unknown>>> {
  const out = new Map<string, Record<string, unknown>>();

  for (const file of await readdir(shipped, { recursive: true })) {
    // The raise-code catalog is a JSON array, not a JSON Schema, and the listing
    // names the folders too.
    if (file === "error-codes.json" || !file.endsWith(".json")) {
      continue;
    }

    out.set(
      file,
      JSON.parse(await readFile(new URL(file, shipped), "utf-8")) as Record<
        string,
        unknown
      >,
    );
  }

  return out;
}

/** A validator with every shipped schema registered under its `$id`. */
async function shippedValidator() {
  const ajv = new Ajv2020({ strict: true, allErrors: true });
  addFormats(ajv);

  for (const schema of (await shippedSchemas()).values()) {
    ajv.addSchema(schema);
  }

  return ajv;
}

/** Validates a document against the shipped schema its `$schema` names. */
async function checker() {
  const ajv = await shippedValidator();

  return (document: Record<string, unknown>) => {
    const validate = ajv.getSchema(String(document["$schema"]));

    expect(validate).toBeTypeOf("function");

    void validate!(document);

    return validate!.errors ?? [];
  };
}

describe("JSON Schema 2020-12", () => {
  it("SPEC_PINS.jsonSchema names the dialect every schema declares", () => {
    expect(SPEC_PINS.jsonSchema).toBe("2020-12");
    expect(DIALECT).toContain(SPEC_PINS.jsonSchema);
  });

  it("every shipped schema declares the 2020-12 dialect and is valid against its meta-schema", async () => {
    const meta = metaSchema2020();

    for (const [file, schema] of await shippedSchemas()) {
      expect([file, schema["$schema"], problems(meta, schema)]).toEqual([
        file,
        DIALECT,
        [],
      ]);
    }
  });

  it("every shipped schema compiles in strict mode (no unknown keywords or formats)", async () => {
    const ajv = await shippedValidator();

    for (const schema of (await shippedSchemas()).values()) {
      expect(ajv.getSchema(String(schema["$id"]))).toBeTypeOf("function");
    }
  });

  it("the generated table schemas are valid 2020-12 schemas", () => {
    // SAFETY: the jsonSchema() generator writes an object with $schema.
    const generatedSchema = getJsonFixture("generated-camel.schema.json") as {
      $schema: string;
    };

    expect(generatedSchema.$schema).toBe(DIALECT);
    expect(problems(metaSchema2020(), generatedSchema)).toEqual([]);
  });

  // The doctor report runs every rule, so it has a test of its own.
  it("config and snapshot documents validate against the schemas they name in `$schema`", async () => {
    const check = await checker();

    expect(
      check({
        $schema: CONFIG_SCHEMA_URL,
        database: { schemas: ["public"] },
        gen: { casing: "camel" },
      }),
    ).toEqual([]);
    expect(
      check({ $schema: CONFIG_SCHEMA_URL, gen: { casing: "kebab" } }),
    ).not.toEqual([]);
    expect(check(fixture as unknown as Record<string, unknown>)).toEqual([]);
  });

  it("a doctor report validates against the schema it names in `$schema`", async () => {
    const check = await checker();

    const context = {
      config: resolveConfig({}, "/project"),
      snapshot: fixture,
      configToml: makeSupabaseConfig({
        path: "supabase/config.toml",
        dir: "supabase",
        text: "[auth]\njwt_expiry = 7200\n",
        document: parseToml("[auth]\njwt_expiry = 7200\n"),
        parser: "smol-toml" as const,
        format: "toml",
      }),
      envFiles: [{ path: ".env", text: "SUPABASE_SECRET_KEY=x\n" }],
      gitignore: "",
      sources: [],
    };

    const findings = await runRules(
      context,
      RULES.filter((rule) => rule.code !== "BS303"),
    );

    const report = JSON.parse(
      formatReport(findings, {
        format: "json",
        rules: RULES,
        version: "0.0.0",
        fallbackFile: "package.json",
      }),
    ) as Record<string, unknown>;

    expect(check(report)).toEqual([]);
  });
});
