import { describe, expect, it } from "vitest";

import type { Contract } from "../../src/index.ts";

import { contractSchema } from "../../src/index.ts";
import contract from "../fixtures/contract.js";

describe("contractSchema", () => {
  it("carries the contract's metadata and its hashes", () => {
    const { meta } = contractSchema(contract);

    expect(meta.tables).toBe(contract.schema.tables);
    expect(meta.contract).toEqual({
      hash: contract.hash,
      storage: contract.storage,
    });
  });

  it("refuses a version it does not know", () => {
    // SAFETY: a file from a later release, which the types can't describe.
    const later = { ...contract, version: 2 } as unknown as Contract;

    expect(() => contractSchema(later)).toThrow(
      /unsupported contract version 2/,
    );
  });
});
