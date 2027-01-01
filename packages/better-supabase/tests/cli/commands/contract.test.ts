import { cp, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { getContract } from "../../../src/cli/contract/read.ts";

const FIXTURES = new URL("../../fixtures/", import.meta.url).pathname;

let dir = "";

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "bsb-contract-"));

  await Promise.all(
    ["contract.json", "contract.objects.json"].map((name) =>
      cp(join(FIXTURES, name), join(dir, name)),
    ),
  );
});

afterAll(() => rm(dir, { recursive: true, force: true }));

describe("getContract", () => {
  it("reads the contract with its object hashes", async () => {
    const { contract, objects } = await getContract(join(dir, "contract.json"));

    expect(objects?.storage).toBe(contract.storage);
  });

  it("refuses an edited contract", async () => {
    const text = await readFile(join(dir, "contract.json"), "utf-8");
    const edited = join(dir, "edited.json");
    await writeFile(
      edited,
      text.replace('"nullable":true', '"nullable":false'),
    );

    await expect(getContract(edited)).rejects.toThrow(
      /edited by hand or merged/,
    );
  });

  it("drops object hashes that belong to another contract", async () => {
    const copy = join(dir, "copy.json");
    await cp(join(dir, "contract.json"), copy);
    await writeFile(
      join(dir, "copy.objects.json"),
      '{"version":1,"storage":"sha256:other","objects":{}}',
    );

    expect((await getContract(copy)).objects).toBeUndefined();
  });

  it("says what to run without one", async () => {
    await expect(getContract(join(dir, "none.json"))).rejects.toThrow(
      /better-supabase contract emit/,
    );
  });
});
