import * as v from "valibot";
import { describe, expect, it } from "vitest";

import {
  createStoredValue,
  storedValueBinding,
  storedValueBlock,
  storedValueEvents,
  valueIssueInputSchema,
} from "../../../src/blocks/stored-value/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";
const WALLET_ID = "00000000-0000-4000-8000-0000000000a1";
const LOT_ID = "00000000-0000-4000-8000-0000000000b1";
const MOVE_ID = "00000000-0000-4000-8000-0000000000c1";

const WALLET = {
  id: WALLET_ID,
  organizationId: "org-1",
  partyType: "company",
  partyId: "c1",
  kind: "pack",
  unit: "lesson",
  name: "Lessons",
  status: "active",
  codeHint: "ABCD",
  balance: "7",
  metadata: { source: "shop" },
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const BARE_WALLET = {
  ...WALLET,
  partyType: null,
  partyId: null,
  codeHint: null,
  metadata: null,
  createdBy: null,
  fields: { crm_id: "x" },
};

const LOT = {
  id: LOT_ID,
  walletId: WALLET_ID,
  quantity: "10",
  remaining: "7",
  paid: "1000",
  fundingCurrency: "EUR",
  released: "300",
  refunded: "0",
  expiresAt: AT,
  status: "active",
  source: "purchase",
  referenceType: "order",
  referenceId: "o1",
  note: "bought",
  createdAt: AT,
};

const BARE_LOT = {
  ...LOT,
  fundingCurrency: null,
  expiresAt: null,
  referenceType: null,
  referenceId: null,
  note: null,
};

const MOVE = {
  id: MOVE_ID,
  walletId: WALLET_ID,
  lotId: LOT_ID,
  kind: "consume",
  quantity: "3",
  revenueAmount: "300",
  refundAmount: "0",
  currency: "EUR",
  balanceAfter: "7",
  referenceType: "booking",
  referenceId: "b1",
  restores: MOVE_ID,
  note: "used",
  actorId: "u1",
  createdAt: AT,
};

const BARE_MOVE = {
  ...MOVE,
  lotId: null,
  currency: null,
  referenceType: null,
  referenceId: null,
  restores: null,
  note: null,
  actorId: null,
};

const base = (results: Parameters<typeof fieldsTransport>[0]) => {
  const transport = fieldsTransport(results);

  return {
    transport,
    calls: transport.calls,
    stored: createStoredValue({ transport, tenant: "org-1" }),
  };
};

describe("createStoredValue", () => {
  it("issues value to a party's pack and returns the lot and movement", async () => {
    const { calls, stored } = base({
      issue_stored_value: () => ({
        wallet: { ...WALLET, fields: {} },
        lot: LOT,
        movement: { ...MOVE, kind: "issue" },
        code: null,
      }),
    });

    const issued = await stored
      .issue({
        party: { type: "company", id: "c1" },
        kind: "pack",
        unit: "lesson",
        quantity: 10n,
        paid: money(1000n, "EUR"),
        expiresAt: Temporal.Instant.from(AT),
        source: "purchase",
        reference: { type: "order", id: "o1" },
        requestKey: "k1",
        note: "bought",
        name: "Lessons",
        metadata: { a: 1 },
      })
      .orThrow();

    expect(issued.wallet.balance).toBe(7n);
    expect(issued.wallet.party).toEqual({ type: "company", id: "c1" });
    expect(issued.wallet.metadata).toEqual({ source: "shop" });
    expect(issued.lot.paid).toBe(1000n);
    expect(issued.lot.expiresAt?.toString()).toBe("2026-10-22T10:00:00Z");
    expect(issued.lot.reference).toEqual({ type: "order", id: "o1" });
    expect(issued.movement.restores).toBe(MOVE_ID);
    expect(issued.code).toBeUndefined();
    expect(calls[0]).toEqual([
      "issue_stored_value",
      {
        tenant: "org-1",
        item: {
          partyType: "company",
          partyId: "c1",
          kind: "pack",
          unit: "lesson",
          quantity: "10",
          expiresAt: AT,
          paid: "1000",
          fundingCurrency: "EUR",
          source: "purchase",
          referenceType: "order",
          referenceId: "o1",
          requestKey: "k1",
          note: "bought",
          name: "Lessons",
          metadata: { a: 1 },
        },
      },
    ]);
  });

  it("issues into a wallet by id and a new gift card with its code", async () => {
    const { calls, stored } = base({
      issue_stored_value: () => ({
        wallet: { ...BARE_WALLET, kind: "gift_card", unit: "EUR" },
        lot: BARE_LOT,
        movement: BARE_MOVE,
        code: "ABCD-EFGH-JKLM-NPQR",
      }),
    });

    const card = await stored
      .issue({ kind: "gift_card", unit: "EUR", quantity: 5000n })
      .orThrow();

    expect(card.code).toBe("ABCD-EFGH-JKLM-NPQR");
    expect(card.wallet.party).toBeUndefined();
    expect(card.lot.fundingCurrency).toBeUndefined();
    expect(card.movement.lotId).toBeUndefined();
    expect(calls[0]?.[1]["item"]).toEqual({
      kind: "gift_card",
      unit: "EUR",
      quantity: "5000",
    });

    await stored.issue({ walletId: WALLET_ID, quantity: 1n }).orThrow();

    expect(calls[1]?.[1]["item"]).toEqual({
      walletId: WALLET_ID,
      quantity: "1",
    });
  });

  it("parses and validates the wallet's extra fields", async () => {
    const transport = fieldsTransport({
      issue_stored_value: () => ({
        wallet: BARE_WALLET,
        lot: LOT,
        movement: MOVE,
        code: null,
      }),
    });

    const typed = createStoredValue({
      transport,
      tenant: "org-1",
      fields: v.object({ crm_id: v.string() }),
    });

    const issued = await typed
      .issue({ walletId: WALLET_ID, quantity: 1n, fields: { crm_id: "x" } })
      .orThrow();

    expect(issued.wallet.fields.crm_id).toBe("x");
    expect(transport.calls[0]?.[1]["fields"]).toEqual({ crm_id: "x" });

    const refused = await typed.issue({
      walletId: WALLET_ID,
      quantity: 1n,
      // @ts-expect-error crm_id is a string
      fields: { crm_id: 1 },
    });

    expect(refused.ok).toBe(false);
  });

  it("consumes by wallet, code or party and reads the movements", async () => {
    const { calls, stored } = base({
      consume_stored_value: () => ({
        wallet: { ...WALLET, fields: {} },
        movements: [MOVE, BARE_MOVE],
      }),
    });

    const spent = await stored
      .consume({
        walletId: WALLET_ID,
        quantity: 3n,
        reference: { type: "booking", id: "b1" },
        requestKey: "k2",
        note: "used",
      })
      .orThrow();

    expect(spent.movements).toHaveLength(2);
    expect(spent.movements[0]?.revenueAmount).toBe(300n);
    expect(spent.movements[1]?.currency).toBeUndefined();

    await stored.consume({ code: "ABCD", quantity: 1n }).orThrow();

    await stored
      .consume({
        party: { type: "company", id: "c1" },
        kind: "credit",
        unit: "EUR",
        quantity: 1n,
      })
      .orThrow();

    expect(calls[0]?.[1]["item"]).toEqual({
      walletId: WALLET_ID,
      quantity: "3",
      referenceType: "booking",
      referenceId: "b1",
      requestKey: "k2",
      note: "used",
    });
    expect(calls[1]?.[1]["item"]).toEqual({ code: "ABCD", quantity: "1" });
    expect(calls[2]?.[1]["item"]).toEqual({
      partyType: "company",
      partyId: "c1",
      kind: "credit",
      unit: "EUR",
      quantity: "1",
    });
  });

  it("refunds, restores and expires", async () => {
    const { calls, stored } = base({
      refund_stored_value: () => ({
        wallet: { ...WALLET, fields: {} },
        movements: [{ ...MOVE, kind: "refund", refundAmount: "400" }],
      }),
      restore_stored_value: () => ({
        wallet: { ...WALLET, fields: {} },
        movements: [{ ...MOVE, kind: "restore" }],
      }),
      expire_stored_value: () => [
        {
          lotId: LOT_ID,
          walletId: WALLET_ID,
          movementId: MOVE_ID,
          quantity: "7",
        },
      ],
    });

    const refunded = await stored
      .refund({
        walletId: WALLET_ID,
        lotId: LOT_ID,
        quantity: 5n,
        requestKey: "k3",
        note: "returned",
      })
      .orThrow();

    expect(refunded.movements[0]?.refundAmount).toBe(400n);
    expect(calls[0]?.[1]["item"]).toEqual({
      walletId: WALLET_ID,
      lotId: LOT_ID,
      quantity: "5",
      requestKey: "k3",
      note: "returned",
    });

    await stored.refund({ walletId: WALLET_ID }).orThrow();

    expect(calls[1]?.[1]["item"]).toEqual({ walletId: WALLET_ID });

    const restored = await stored
      .restore({ movementId: MOVE_ID, note: "cancelled" })
      .orThrow();

    expect(restored.movements[0]?.kind).toBe("restore");
    expect(calls[2]).toEqual([
      "restore_stored_value",
      { movement_id: MOVE_ID, note: "cancelled" },
    ]);

    await stored.restore({ movementId: MOVE_ID }).orThrow();

    expect(calls[3]?.[1]["note"]).toBeNull();

    const expired = await stored
      .expire({ asOf: Temporal.Instant.from(AT) })
      .orThrow();

    expect(expired).toEqual([
      { lotId: LOT_ID, walletId: WALLET_ID, movementId: MOVE_ID, quantity: 7n },
    ]);
    expect(calls[4]?.[1]).toEqual({ tenant: "org-1", as_of: AT });

    await stored.expire().orThrow();

    expect(calls[5]?.[1]["as_of"]).toBeNull();
  });

  it("reads wallets, lots, movements, balances and the liability", async () => {
    const { calls, stored } = base({
      close_value_wallet: () => ({ ...WALLET, fields: {}, status: "closed" }),
      get_value_wallet: () => ({ ...WALLET, fields: {} }),
      find_gift_card: (args) =>
        args["code"] === "KNOWN" ? { ...WALLET, fields: {} } : null,
      list_value_wallets: () => [{ ...WALLET, fields: {} }],
      list_value_lots: () => [LOT],
      list_value_movements: () => [MOVE],
      value_balances: () => [
        {
          walletId: WALLET_ID,
          kind: "pack",
          unit: "lesson",
          balance: "7",
          nextExpiry: AT,
        },
        {
          walletId: WALLET_ID,
          kind: "credit",
          unit: "EUR",
          balance: "0",
          nextExpiry: null,
        },
      ],
      stored_value_liability: () => ({
        currencies: [
          {
            currency: "EUR",
            paid: "1000",
            released: "300",
            refunded: "100",
            outstanding: "600",
          },
        ],
        units: [{ unit: "lesson", outstanding: "7" }],
      }),
    });

    expect(
      (await stored.close({ walletId: WALLET_ID, note: "x" }).orThrow()).status,
    ).toBe("closed");
    expect((await stored.get(WALLET_ID).orThrow()).name).toBe("Lessons");
    expect(await stored.findGiftCard("KNOWN").orThrow()).not.toBeNull();
    expect(await stored.findGiftCard("NOPE").orThrow()).toBeNull();

    const listed = await stored
      .list({
        party: { type: "company", id: "c1" },
        kind: "pack",
        unit: "lesson",
        status: "active",
        search: "les",
        pageSize: 5,
      })
      .orThrow();

    expect(listed).toHaveLength(1);
    expect(
      calls.find(([fn]) => fn === "list_value_wallets")?.[1]["filters"],
    ).toEqual({
      kind: "pack",
      unit: "lesson",
      status: "active",
      partyType: "company",
      partyId: "c1",
      search: "les",
      limit: 5,
    });

    await stored.list().orThrow();

    expect((await stored.lots(WALLET_ID).orThrow())[0]?.remaining).toBe(7n);
    expect(
      (await stored.movements({ walletId: WALLET_ID, limit: 5 }).orThrow())[0]
        ?.kind,
    ).toBe("consume");

    await stored.movements({ walletId: WALLET_ID }).orThrow();

    const balances = await stored
      .balances({ type: "company", id: "c1" })
      .orThrow();

    expect(balances[0]?.nextExpiry?.toString()).toBe("2026-10-22T10:00:00Z");
    expect(balances[1]?.nextExpiry).toBeUndefined();

    const liability = await stored.liability().orThrow();

    expect(liability.currencies[0]?.outstanding).toEqual(money(600n, "EUR"));
    expect(liability.units[0]).toEqual({ unit: "lesson", outstanding: 7n });
  });

  it("pages, facets and counts through the list surface", async () => {
    const { stored } = base({
      list_value_wallets: () => ({
        items: [{ ...WALLET, fields: {} }],
        next: null,
        total: null,
      }),
    });

    expect(typeof stored.walletFacets).toBe("function");
    expect(typeof stored.walletCount).toBe("function");
    expect((await stored.walletPage().orThrow()).items).toHaveLength(1);
  });

  it("asks for a tenant on organization-scoped calls", async () => {
    const transport = fieldsTransport({});
    const stored = createStoredValue({ transport });

    expect((await stored.issue({ walletId: WALLET_ID, quantity: 1n })).ok).toBe(
      false,
    );
    expect(
      (await stored.consume({ walletId: WALLET_ID, quantity: 1n })).ok,
    ).toBe(false);
    expect((await stored.refund({ walletId: WALLET_ID })).ok).toBe(false);
    expect((await stored.expire()).ok).toBe(false);
    expect((await stored.findGiftCard("X")).ok).toBe(false);
    expect((await stored.list()).ok).toBe(false);
    expect((await stored.balances({ type: "company", id: "c1" })).ok).toBe(
      false,
    );
    expect((await stored.liability()).ok).toBe(false);
    expect(transport.calls).toEqual([]);
  });
});

describe("the stored-value manifest", () => {
  it("declares its events, binding and input schema", () => {
    expect(storedValueBlock.name).toBe("stored-value");
    expect(storedValueEvents.types).toContain("value_movement.consumed");
    expect(storedValueBinding.module).toBe("stored-value");
    expect(valueIssueInputSchema.spec).toBeDefined();
  });

  it("reads a party's balances through the binding", async () => {
    const { stored } = base({
      value_balances: () => [
        {
          walletId: WALLET_ID,
          kind: "pack",
          unit: "lesson",
          balance: "7",
          nextExpiry: null,
        },
      ],
    });

    const read = await storedValueBinding
      .get(stored, { type: "company", id: "c1" }, undefined)
      .orThrow();

    expect(read).toHaveLength(1);
  });
});
