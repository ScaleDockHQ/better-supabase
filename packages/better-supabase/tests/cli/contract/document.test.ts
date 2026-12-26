import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

import { diffContracts, diffLines } from "../../../src/cli/contract/diff.ts";
import {
  buildContract,
  contractFiles,
  contractHash,
  contractPaths,
  serializeContract,
} from "../../../src/cli/contract/document.ts";
import { schema as fixture } from "../../fixtures/generated.ts";

const { contract: _identity, ...meta } = fixture.meta;

const storage = {
  hash: `sha256:${"a".repeat(64)}`,
  objects: { "table public.notes": "1", "table public.tags": "2" },
};

const contract = buildContract(meta, storage);

describe("contractPaths", () => {
  it("gives two modules in one folder a contract each", () => {
    expect(contractPaths("src/db/generated.ts")).toEqual({
      json: "src/db/contract.json",
      js: "src/db/contract.js",
      dts: "src/db/contract.d.ts",
      objects: "src/db/contract.objects.json",
    });
    expect(contractPaths("schema.ts").json).toBe("schema.contract.json");
  });
});

describe("contract hash", () => {
  it("does not depend on key order or layout", () => {
    const { schema, ...rest } = contract;

    const reordered = {
      ...rest,
      schema: {
        ...schema,
        tables: Object.fromEntries(Object.entries(schema.tables).toReversed()),
      },
    };

    expect(contractHash(reordered)).toBe(contract.hash);

    // SAFETY: the serializer wrote a contract, and parsing it returns the same shape.
    const parsed = JSON.parse(serializeContract(contract)) as typeof contract;

    expect(contractHash(parsed)).toBe(contract.hash);
  });

  it("changes with the database and with the client's view of it", () => {
    expect(
      buildContract(meta, { ...storage, hash: `sha256:${"b".repeat(64)}` })
        .hash,
    ).not.toBe(contract.hash);
    expect(buildContract({ ...meta, casing: "camel" }, storage).hash).not.toBe(
      contract.hash,
    );
  });
});

describe("contractFiles", () => {
  it("puts each table on its own line and keeps object hashes apart", () => {
    const files = contractFiles(
      contract,
      storage,
      "src/db/generated.ts",
      "better-supabase",
    );

    const [json, objects, js, dts] = files.map((file) => file.contents);
    const [table] = Object.keys(meta.tables);

    expect(json).toMatch(
      new RegExp(`^      "${String(table)}": \\{.*\\},?$`, "m"),
    );
    expect(json).not.toContain("table public.notes");
    expect(objects).toContain('"table public.notes": "1"');
    expect(js).toContain('from "./contract.json" with { type: "json" }');
    expect(dts).toContain('import type { Contract } from "better-supabase"');
  });
});

describe("diffContracts", () => {
  it("names objects and client entries", () => {
    const [name = ""] = Object.keys(meta.tables);
    const { [name]: _dropped, ...tables } = meta.tables;

    const next = buildContract(
      { ...meta, tables, casing: "camel" },
      { hash: `sha256:${"b".repeat(64)}`, objects: {} },
    );

    const diff = diffContracts(
      {
        contract,
        objects: { version: 1, storage: "", objects: storage.objects },
      },
      {
        contract: next,
        objects: {
          version: 1,
          storage: "",
          objects: { "table public.notes": "9", "enum public.kind": "3" },
        },
      },
    );

    expect(diff.equal).toBe(false);
    expect(diff.objects && diffLines(diff.objects)).toEqual([
      "  + enum public.kind",
      "  - table public.tags",
      "  ~ table public.notes",
    ]);
    expect(diff.schema.removed).toEqual([`tables.${name}`]);
    expect(diff.schema.changed).toEqual(["casing"]);
  });

  it("leaves objects out when one side has none", () => {
    expect(diffContracts({ contract }, { contract })).toEqual({
      equal: true,
      schema: { added: [], removed: [], changed: [] },
    });
  });
});

describe("contract-v1.json", () => {
  it("lists every required field the document has", async () => {
    const text = await readFile(
      new URL("../../../schemas/contract-v1.json", import.meta.url),
      "utf-8",
    );

    // SAFETY: the published schema is a JSON object with these keys.
    const schema = JSON.parse(text) as {
      readonly required: readonly string[];
      readonly properties: Readonly<Record<string, unknown>>;
    };

    expect(schema.required.toSorted()).toEqual(
      Object.keys(contract).toSorted(),
    );
    expect(Object.keys(schema.properties)).toEqual(
      expect.arrayContaining(Object.keys(contract)),
    );
  });
});
