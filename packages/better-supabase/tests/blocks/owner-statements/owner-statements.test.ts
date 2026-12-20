import { describe, expect, it, vi } from "vitest";

import {
  createOwnerStatements,
  ownerStatementsBlock,
  ownerStatementsEvents,
} from "../../../src/blocks/owner-statements/index.ts";

describe("owner-statements block client", () => {
  it("exports manifest and events", () => {
    expect(ownerStatementsBlock.name).toBe("owner-statements");
    expect(ownerStatementsEvents).toBeDefined();
  });

  it("calls all five RPCs with defaults and explicit options", async () => {
    const call = vi.fn().mockResolvedValue({ ok: true });
    const client = createOwnerStatements({ transport: { call } });

    await client.setAgreement({
      tenant: "t1",
      assetId: "a1",
      ownerType: "contact",
      ownerId: "c1",
      feeBps: 1500,
    });
    await client.setAgreement({
      tenant: "t1",
      assetId: "a1",
      ownerType: "contact",
      ownerId: "c1",
      feeBps: 1000,
      period: "quarterly",
      currency: "USD",
    });
    await client.addCost({
      tenant: "t1",
      assetId: "a1",
      ownerType: "contact",
      ownerId: "c1",
      amount: 500,
      description: "Cleaning",
    });
    await client.addCost({
      tenant: "t1",
      assetId: "a1",
      ownerType: "contact",
      ownerId: "c1",
      amount: 500,
      description: "Repair",
      occurredOn: "2026-12-01",
      currency: "USD",
    });
    await client.run({
      tenant: "t1",
      periodStart: "2026-12-01",
      periodEnd: "2026-12-31",
    });
    await client.approve("st-1");
    await client.pay({ statementId: "st-1" });
    await client.pay({ statementId: "st-1", idempotencyKey: "k-1" });

    expect(call).toHaveBeenCalledTimes(8);

    const hooked = createOwnerStatements({ transport: { call }, hooks: {} });

    await hooked.approve("st-2");

    expect(call).toHaveBeenCalledTimes(9);
  });
});
