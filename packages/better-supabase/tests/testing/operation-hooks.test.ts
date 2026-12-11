import { describe, expect, it } from "vitest";

import { dbError } from "../../src/core/errors.ts";
import { testOperationHooks } from "../../src/testing/index.ts";

describe("testOperationHooks", () => {
  it("passes for hooks that accept and for hooks that refuse", async () => {
    const accepting = await testOperationHooks(
      { apiVersion: 1, placed: () => {} },
      "placed",
      { id: "1" },
    );

    expect(accepting.checks.every((check) => check.ok)).toBe(true);

    const refusing = await testOperationHooks(
      { placed: () => dbError("forbidden", "no") },
      "placed",
      { id: "1" },
    );

    expect(refusing.checks.every((check) => check.ok)).toBe(true);
  });

  it("fails for a hook set built for another API and a throwing handler", async () => {
    await expect(
      testOperationHooks({ apiVersion: 2 }, "placed", {}),
    ).rejects.toThrow("OperationHooks");

    await expect(
      testOperationHooks(
        {
          placed: () => {
            throw new Error("no");
          },
        },
        "placed",
        {},
      ),
    ).rejects.toThrow("OperationHooks");
  });
});
