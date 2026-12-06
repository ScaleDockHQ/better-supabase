import { describe, expect, it } from "vitest";

import { FORMER_BLOCK_NAMES } from "../../src/sql/former-block-names.ts";

describe("FORMER_BLOCK_NAMES", () => {
  it("reserves the names of renamed blocks, from api/naming.json", () => {
    expect(Object.fromEntries(FORMER_BLOCK_NAMES)).toEqual({
      "time-entries": "time-tracking",
      "bulk-actions": "bulk",
      webhooks: "webhooks-out",
      "incoming-webhooks": "webhooks-in",
    });
  });
});
