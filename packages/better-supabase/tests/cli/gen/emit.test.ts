import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { gzipSync } from "node:zlib";
import { expect, test } from "vitest";

import type { FunctionMeta } from "../../../src/schema/types.ts";

import { emitFunctions } from "../../../src/cli/gen/emit.ts";

test("packs large RPC catalogues without losing arguments, codecs or overloads", async () => {
  const functions: Record<string, FunctionMeta> = {};

  for (let index = 0; index < 750; index += 1) {
    const name = `get_organization_${String(index)}`;
    functions[name] = {
      name,
      schema: "public",
      args: [{ name: "p_organization_id", type: "uuid" }],
      returns: "jsonb",
      returnsSet: false,
      volatility: "stable",
    };
  }

  const signature = {
    args: [{ name: 'quoted "id"', type: "int8", optional: true }],
    returns: "record",
    returnsSet: true,
    volatility: "volatile",
    result: { columns: [{ db: "org_id", name: "orgId", codec: "bigint" }] },
  } as const;

  functions["report"] = {
    ...signature,
    name: "report",
    schema: "reports",
    overloads: [
      signature,
      { ...signature, args: [], result: { table: "reports" } },
    ],
  };
  functions["total"] = {
    name: "total",
    schema: "public",
    args: [],
    returns: "jsonb",
    returnsSchema: "totalSchema",
    returnsSet: false,
    volatility: "immutable",
  };

  const source = emitFunctions(functions);
  const folder = await mkdtemp(join(tmpdir(), "rpc-catalog-"));

  try {
    const file = join(folder, "generated.functions.mjs");
    await writeFile(file, source);
    const loaded: unknown = createRequire(import.meta.url)(file);

    expect(loaded).toHaveProperty("default", functions);

    const json = JSON.stringify(functions);

    expect(source.length).toBeLessThan(json.length);
    expect(gzipSync(source).length).toBeLessThan(gzipSync(json).length);
  } finally {
    await rm(folder, { recursive: true, force: true });
  }
});
