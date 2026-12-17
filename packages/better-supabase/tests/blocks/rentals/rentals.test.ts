import * as v from "valibot";
import { describe, expect, it } from "vitest";

import {
  createRentals,
  rentalInputSchema,
  rentalRateInputSchema,
  rentalsBinding,
  rentalsBlock,
  rentalsEvents,
} from "../../../src/blocks/rentals/index.ts";
import { money } from "../../../src/commerce/money.ts";

const AT = "2026-10-22T10:00:00Z";
const END = "2026-10-25T10:00:00Z";
const CONTACT = { type: "contact", id: "c1" };
const ASSET = "00000000-0000-4000-8000-000000000001";

const RATE = {
  id: "rate-1",
  organizationId: "org-1",
  assetId: ASSET,
  assetKind: "car",
  name: "Day rate",
  unit: "day",
  price: "5000",
  currency: "EUR",
  minUnits: 2,
  seasonFrom: "2026-06-01",
  seasonTo: "2026-09-30T00:00:00Z",
  includedUsage: "200",
  usageUnit: "km",
  overagePrice: "30",
  latePrice: "1000",
  graceMinutes: 30,
  fuelPrice: "50",
  deposit: "30000",
  turnoverMinutes: 60,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const BARE_RATE = {
  ...RATE,
  id: "rate-2",
  assetId: null,
  assetKind: undefined,
  seasonFrom: null,
  seasonTo: "",
  includedUsage: null,
  usageUnit: null,
  active: false,
};

const RENTAL = {
  id: "r1",
  organizationId: "org-1",
  assetId: ASSET,
  kind: "rental",
  partyType: "contact",
  partyId: "c1",
  title: "Van rental",
  status: "returned",
  startsAt: AT,
  endsAt: END,
  turnoverMinutes: 60,
  blockedUntil: "2026-10-25T11:00:00Z",
  rateId: "rate-1",
  unit: "day",
  units: 3,
  unitPrice: "5000",
  currency: "EUR",
  includedUsage: "600",
  usageUnit: "km",
  overagePrice: "30",
  latePrice: "1000",
  graceMinutes: 30,
  fuelPrice: "50",
  deposit: "30000",
  depositHeld: "30000",
  total: "15000",
  balanceDue: "15000",
  checkedOutAt: AT,
  outMeter: "1200",
  outFuel: 100,
  outNotes: "clean",
  returnedAt: END,
  inMeter: "1900",
  inFuel: 80,
  inNotes: "scratch",
  closedAt: END,
  cancelledAt: END,
  cancelReason: "changed plans",
  metadata: { plate: "AB-1" },
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const BLOCK = {
  id: "b1",
  organizationId: "org-1",
  assetId: ASSET,
  kind: "block",
  partyType: null,
  partyId: null,
  title: "Service",
  status: "reserved",
  startsAt: AT,
  endsAt: END,
  turnoverMinutes: 0,
  blockedUntil: END,
  rateId: null,
  unit: null,
  units: null,
  unitPrice: null,
  currency: null,
  includedUsage: null,
  usageUnit: null,
  overagePrice: null,
  latePrice: null,
  graceMinutes: 0,
  fuelPrice: null,
  deposit: null,
  depositHeld: "0",
  total: "0",
  balanceDue: "0",
  checkedOutAt: null,
  outMeter: "",
  outFuel: "full",
  outNotes: null,
  returnedAt: null,
  inMeter: null,
  inFuel: null,
  inNotes: null,
  closedAt: null,
  cancelledAt: null,
  cancelReason: null,
  metadata: null,
  createdBy: null,
  createdAt: AT,
  updatedAt: AT,
};

const LINE = {
  id: "ln1",
  organizationId: "org-1",
  rentalId: "r1",
  kind: "extra",
  description: "Child seat",
  quantity: "2",
  unitPrice: "500",
  amount: "1000",
  currency: "EUR",
  transactionId: "t1",
  createdBy: "u1",
  createdAt: AT,
};

type Reply = (args: Readonly<Record<string, unknown>>) => object;

function fakeTransport(
  results: Record<string, unknown>,
  replies: Record<string, Reply> = {},
) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        const reply = replies[fn];

        return Promise.resolve(reply ? reply(args) : results[fn]);
      },
    },
  };
}

const validate = (
  schema: { "~standard": { validate: (value: unknown) => unknown } },
  value: unknown,
) =>
  // SAFETY: the entity schemas validate synchronously and return issues or a value.
  schema["~standard"].validate(value) as { issues?: unknown[] };

const instant = (value: string) => Temporal.Instant.from(value);

describe("createRentals rates", () => {
  it("saves a rate with every option in its item", async () => {
    const fake = fakeTransport({ save_rental_rate: RATE });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rate = await rentals
      .saveRate({
        id: "rate-1",
        assetId: ASSET,
        assetKind: "car",
        name: "Day rate",
        unit: "day",
        price: money(5000n, "EUR"),
        minUnits: 2,
        seasonFrom: Temporal.PlainDate.from("2026-06-01"),
        seasonTo: Temporal.PlainDate.from("2026-09-30"),
        includedUsage: 200,
        usageUnit: "km",
        overagePrice: money(30n, "EUR"),
        latePrice: money(1000n, "EUR"),
        graceMinutes: 30,
        fuelPrice: money(50n, "EUR"),
        deposit: money(30_000n, "EUR"),
        turnoverMinutes: 60,
        active: true,
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "save_rental_rate",
        {
          tenant: "o",
          item: {
            id: "rate-1",
            assetId: ASSET,
            assetKind: "car",
            name: "Day rate",
            unit: "day",
            price: "5000",
            currency: "EUR",
            minUnits: 2,
            seasonFrom: "2026-06-01",
            seasonTo: "2026-09-30",
            includedUsage: 200,
            usageUnit: "km",
            overagePrice: "30",
            latePrice: "1000",
            graceMinutes: 30,
            fuelPrice: "50",
            deposit: "30000",
            turnoverMinutes: 60,
            active: true,
          },
        },
      ],
    ]);
    expect(rate).toMatchObject({
      id: "rate-1",
      organizationId: "org-1",
      assetId: ASSET,
      assetKind: "car",
      name: "Day rate",
      unit: "day",
      price: money(5000n, "EUR"),
      minUnits: 2,
      includedUsage: 200,
      usageUnit: "km",
      overagePrice: money(30n, "EUR"),
      latePrice: money(1000n, "EUR"),
      graceMinutes: 30,
      fuelPrice: money(50n, "EUR"),
      deposit: money(30_000n, "EUR"),
      turnoverMinutes: 60,
      active: true,
    });
    expect(rate.seasonFrom?.toString()).toBe("2026-06-01");
    expect(rate.seasonTo?.toString()).toBe("2026-09-30");
    expect(rate.createdAt.toString()).toBe(AT);
  });

  it("sends only the unit and price of a bare rate, and leaves out empty columns", async () => {
    const fake = fakeTransport({ save_rental_rate: BARE_RATE });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rate = await rentals
      .saveRate({ unit: "day", price: money(5000n, "EUR") })
      .orThrow();

    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "o",
      item: { unit: "day", price: "5000", currency: "EUR" },
    });
    expect(rate.active).toBe(false);

    for (const key of [
      "assetId",
      "assetKind",
      "seasonFrom",
      "seasonTo",
      "includedUsage",
      "usageUnit",
    ]) {
      expect(rate).not.toHaveProperty(key);
    }
  });

  it("rejects a rate amount in another currency before calling the database", async () => {
    const fake = fakeTransport({});
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });
    const price = money(5000n, "EUR");
    const usd = money(1n, "USD");

    for (const other of [
      { overagePrice: usd },
      { latePrice: usd },
      { fuelPrice: usd },
      { deposit: usd },
    ]) {
      const result = await rentals.saveRate({ unit: "day", price, ...other });

      expect(result.ok ? undefined : result.error.hint).toBe(
        "RENTAL_TERMS_INVALID",
      );
    }

    expect(fake.calls).toEqual([]);
  });

  it("lists rates with and without options", async () => {
    const fake = fakeTransport({ list_rental_rates: [RATE, BARE_RATE] });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rates = await rentals
      .rates({ assetId: ASSET, includeInactive: true })
      .orThrow();

    await rentals.rates().orThrow();

    expect(rates.map((rate) => rate.id)).toEqual(["rate-1", "rate-2"]);
    expect(fake.calls).toEqual([
      [
        "list_rental_rates",
        { tenant: "o", asset_id: ASSET, include_inactive: true },
      ],
      [
        "list_rental_rates",
        { tenant: "o", asset_id: null, include_inactive: false },
      ],
    ]);
  });

  it("quotes a period and lists the free assets", async () => {
    const fake = fakeTransport(
      {
        list_available_rental_assets: [{ id: ASSET, name: "Van", kind: "car" }],
      },
      {
        quote_rental: (args) => ({
          rateId: "rate-1",
          rateName: "Day rate",
          unit: "day",
          units: 3,
          unitPrice: "5000",
          amount: "15000",
          currency: "EUR",
          deposit: "30000",
          available: args["rate_id"] === null,
          ...(args["rate_id"] === null
            ? { includedUsage: "600", usageUnit: "km" }
            : { includedUsage: null, usageUnit: null }),
        }),
      },
    );

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });
    const period = { startsAt: instant(AT), endsAt: instant(END) };

    const picked = await rentals.quote({ assetId: ASSET, ...period }).orThrow();

    const chosen = await rentals
      .quote({ assetId: ASSET, ...period, rateId: "rate-1" })
      .orThrow();

    const free = await rentals
      .available({ kind: "car", ...period, pageSize: 5 })
      .orThrow();

    await rentals.available(period).orThrow();

    expect(picked).toEqual({
      rateId: "rate-1",
      rateName: "Day rate",
      unit: "day",
      units: 3,
      unitPrice: money(5000n, "EUR"),
      amount: money(15_000n, "EUR"),
      deposit: money(30_000n, "EUR"),
      billingInterval: "on_close",
      available: true,
      includedUsage: 600,
      usageUnit: "km",
    });
    expect(chosen.available).toBe(false);
    expect(chosen).not.toHaveProperty("includedUsage");
    expect(chosen).not.toHaveProperty("usageUnit");
    expect(free).toEqual([{ id: ASSET, name: "Van", kind: "car" }]);
    expect(fake.calls).toEqual([
      [
        "quote_rental",
        {
          tenant: "o",
          asset_id: ASSET,
          starts_at: AT,
          ends_at: END,
          rate_id: null,
        },
      ],
      [
        "quote_rental",
        {
          tenant: "o",
          asset_id: ASSET,
          starts_at: AT,
          ends_at: END,
          rate_id: "rate-1",
        },
      ],
      [
        "list_available_rental_assets",
        { tenant: "o", kind: "car", starts_at: AT, ends_at: END, page_size: 5 },
      ],
      [
        "list_available_rental_assets",
        {
          tenant: "o",
          kind: null,
          starts_at: AT,
          ends_at: END,
          page_size: null,
        },
      ],
    ]);
  });
});

describe("createRentals rentals", () => {
  it("creates a rental with its options and parses every column", async () => {
    const fake = fakeTransport({ create_rental: RENTAL });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rental = await rentals
      .create({
        assetId: ASSET,
        party: CONTACT,
        startsAt: instant(AT),
        endsAt: instant(END),
        rateId: "rate-1",
        unitPrice: money(5000n, "EUR"),
        deposit: money(30_000n, "EUR"),
        turnoverMinutes: 60,
        quote: true,
        title: "Van rental",
        metadata: { plate: "AB-1" },
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "create_rental",
        {
          tenant: "o",
          asset_id: ASSET,
          party_type: "contact",
          party_id: "c1",
          starts_at: AT,
          ends_at: END,
          options: {
            rateId: "rate-1",
            unitPrice: "5000",
            deposit: "30000",
            turnoverMinutes: 60,
            quote: true,
            title: "Van rental",
            metadata: { plate: "AB-1" },
          },
        },
      ],
    ]);
    expect(rental).toMatchObject({
      id: "r1",
      organizationId: "org-1",
      assetId: ASSET,
      kind: "rental",
      party: CONTACT,
      title: "Van rental",
      status: "returned",
      turnoverMinutes: 60,
      rateId: "rate-1",
      unit: "day",
      units: 3,
      unitPrice: money(5000n, "EUR"),
      includedUsage: 600,
      usageUnit: "km",
      overagePrice: money(30n, "EUR"),
      latePrice: money(1000n, "EUR"),
      graceMinutes: 30,
      fuelPrice: money(50n, "EUR"),
      deposit: money(30_000n, "EUR"),
      depositHeld: money(30_000n, "EUR"),
      total: money(15_000n, "EUR"),
      balanceDue: money(15_000n, "EUR"),
      outMeter: 1200,
      outFuel: 100,
      outNotes: "clean",
      inMeter: 1900,
      inFuel: 80,
      inNotes: "scratch",
      cancelReason: "changed plans",
      metadata: { plate: "AB-1" },
      createdBy: "u1",
      fields: {},
    });
    expect(rental.startsAt.toString()).toBe(AT);
    expect(rental.endsAt.toString()).toBe(END);
    expect(rental.blockedUntil.toString()).toBe("2026-10-25T11:00:00Z");
    expect(rental.checkedOutAt?.toString()).toBe(AT);
    expect(rental.returnedAt?.toString()).toBe(END);
    expect(rental.closedAt?.toString()).toBe(END);
    expect(rental.cancelledAt?.toString()).toBe(END);
  });

  it("sends empty options for a plain rental", async () => {
    const fake = fakeTransport({ create_rental: RENTAL });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const base = {
      assetId: ASSET,
      party: CONTACT,
      startsAt: instant(AT),
      endsAt: instant(END),
    };

    await rentals.create(base).orThrow();
    await rentals.create({ ...base, unitPrice: money(1n, "EUR") }).orThrow();
    await rentals.create({ ...base, deposit: money(1n, "USD") }).orThrow();

    expect(fake.calls.map(([, args]) => args["options"])).toEqual([
      {},
      { unitPrice: "1" },
      { deposit: "1" },
    ]);
    expect(fake.calls[0]?.[1]).not.toHaveProperty("fields");
  });

  it("rejects a deposit in another currency than the price before calling the database", async () => {
    const fake = fakeTransport({});
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const result = await rentals.create({
      assetId: ASSET,
      party: CONTACT,
      startsAt: instant(AT),
      endsAt: instant(END),
      unitPrice: money(5000n, "EUR"),
      deposit: money(1n, "USD"),
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "RENTAL_TERMS_INVALID",
    );
    expect(fake.calls).toEqual([]);
  });

  it("blocks an asset and parses a block without a party or prices", async () => {
    const fake = fakeTransport({ block_rental_asset: BLOCK });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const period = {
      assetId: ASSET,
      startsAt: instant(AT),
      endsAt: instant(END),
    };

    const block = await rentals
      .block({ ...period, reason: "Service" })
      .orThrow();

    await rentals.block(period).orThrow();

    expect(fake.calls).toEqual([
      [
        "block_rental_asset",
        {
          tenant: "o",
          asset_id: ASSET,
          starts_at: AT,
          ends_at: END,
          reason: "Service",
        },
      ],
      [
        "block_rental_asset",
        {
          tenant: "o",
          asset_id: ASSET,
          starts_at: AT,
          ends_at: END,
          reason: null,
        },
      ],
    ]);
    expect(block).toMatchObject({
      id: "b1",
      kind: "block",
      status: "reserved",
      graceMinutes: 0,
      metadata: {},
      fields: {},
    });

    for (const key of [
      "party",
      "rateId",
      "unit",
      "units",
      "unitPrice",
      "includedUsage",
      "usageUnit",
      "overagePrice",
      "latePrice",
      "fuelPrice",
      "deposit",
      "depositHeld",
      "total",
      "balanceDue",
      "checkedOutAt",
      "outMeter",
      "outFuel",
      "outNotes",
      "returnedAt",
      "inMeter",
      "inFuel",
      "inNotes",
      "closedAt",
      "cancelledAt",
      "cancelReason",
      "createdBy",
    ]) {
      expect(block).not.toHaveProperty(key);
    }
  });

  it("leaves out prices a priced rental has no value for, and a half party", async () => {
    const partial = {
      ...Object.fromEntries(
        Object.entries(RENTAL).filter(([key]) => key !== "unitPrice"),
      ),
      partyId: null,
      deposit: null,
      metadata: [1],
      fields: "x",
    };

    const odd = {
      ...RENTAL,
      partyType: undefined,
      metadata: "text",
      fields: { cost_center: "ops" },
    };

    const fake = fakeTransport({ get_rental: partial, confirm_rental: odd });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const first = await rentals.get("r1").orThrow();
    const second = await rentals.confirm("r1").orThrow();

    expect(first).not.toHaveProperty("party");
    expect(first).not.toHaveProperty("unitPrice");
    expect(first).not.toHaveProperty("deposit");
    expect(first.total).toEqual(money(15_000n, "EUR"));
    expect(first.metadata).toEqual({});
    expect(first.fields).toEqual({});
    expect(second).not.toHaveProperty("party");
    expect(second.metadata).toEqual({});
    expect(second.fields).toEqual({ cost_center: "ops" });
  });

  it("confirms, extends, checks out and in, closes and cancels", async () => {
    const fake = fakeTransport({
      confirm_rental: RENTAL,
      extend_rental: RENTAL,
      check_out_rental: RENTAL,
      check_in_rental: RENTAL,
      close_rental: RENTAL,
      cancel_rental: RENTAL,
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    await rentals.confirm("r1").orThrow();
    await rentals.extend({ rentalId: "r1", endsAt: instant(END) }).orThrow();
    await rentals
      .checkOut({
        rentalId: "r1",
        handover: { at: instant(AT), meter: 1200, fuel: 100, notes: "clean" },
      })
      .orThrow();
    await rentals.checkOut({ rentalId: "r1" }).orThrow();
    await rentals
      .checkIn({
        rentalId: "r1",
        handover: {
          at: instant(END),
          meter: 1900,
          fuel: 80,
          notes: "scratch",
          damages: [{ description: "Scratch", amount: money(2500n, "EUR") }],
        },
      })
      .orThrow();
    await rentals.checkIn({ rentalId: "r1" }).orThrow();
    await rentals.close({ rentalId: "r1", applyDeposit: false }).orThrow();
    await rentals.close({ rentalId: "r1" }).orThrow();
    await rentals
      .cancel({
        rentalId: "r1",
        reason: "changed plans",
        fee: money(1000n, "EUR"),
      })
      .orThrow();
    await rentals.cancel({ rentalId: "r1" }).orThrow();

    expect(fake.calls).toEqual([
      ["confirm_rental", { rental_id: "r1" }],
      ["extend_rental", { rental_id: "r1", ends_at: END }],
      [
        "check_out_rental",
        {
          rental_id: "r1",
          handover: { at: AT, meter: 1200, fuel: 100, notes: "clean" },
        },
      ],
      ["check_out_rental", { rental_id: "r1", handover: {} }],
      [
        "check_in_rental",
        {
          rental_id: "r1",
          handover: {
            at: END,
            meter: 1900,
            fuel: 80,
            notes: "scratch",
            damages: [{ description: "Scratch", amount: "2500" }],
          },
        },
      ],
      ["check_in_rental", { rental_id: "r1", handover: {} }],
      ["close_rental", { rental_id: "r1", apply_deposit: false }],
      ["close_rental", { rental_id: "r1", apply_deposit: true }],
      [
        "cancel_rental",
        { rental_id: "r1", reason: "changed plans", fee: "1000" },
      ],
      ["cancel_rental", { rental_id: "r1", reason: null, fee: "0" }],
    ]);
  });

  it("adds lines, records payments and lists lines", async () => {
    const bare = { ...LINE, id: "ln2", transactionId: null, createdBy: null };

    const fake = fakeTransport({
      add_rental_line: LINE,
      record_rental_payment: {
        transactionId: "t2",
        rentalId: "r1",
        amount: "15000",
        currency: "EUR",
        balanceDue: "0",
      },
      list_rental_lines: [LINE, bare],
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const line = await rentals
      .addLine({
        rentalId: "r1",
        line: {
          kind: "extra",
          description: "Child seat",
          quantity: 2,
          unitPrice: money(500n, "EUR"),
        },
      })
      .orThrow();

    await rentals
      .addLine({
        rentalId: "r1",
        line: {
          kind: "fee",
          description: "Fee",
          unitPrice: money(100n, "EUR"),
        },
      })
      .orThrow();

    const payment = await rentals
      .recordPayment({
        rentalId: "r1",
        payment: {
          amount: money(15_000n, "EUR"),
          paidAt: instant(AT),
          reference: "bank-1",
        },
      })
      .orThrow();

    await rentals
      .recordPayment({ rentalId: "r1", payment: { amount: money(1n, "EUR") } })
      .orThrow();

    const lines = await rentals.lines("r1").orThrow();

    expect(line).toMatchObject({
      id: "ln1",
      organizationId: "org-1",
      rentalId: "r1",
      kind: "extra",
      description: "Child seat",
      quantity: 2,
      unitPrice: money(500n, "EUR"),
      amount: money(1000n, "EUR"),
      transactionId: "t1",
      createdBy: "u1",
    });
    expect(line.createdAt.toString()).toBe(AT);
    expect(payment).toEqual({
      transactionId: "t2",
      rentalId: "r1",
      amount: money(15_000n, "EUR"),
      balanceDue: money(0n, "EUR"),
    });
    expect(lines.map((item) => item.id)).toEqual(["ln1", "ln2"]);
    expect(lines[1]).not.toHaveProperty("transactionId");
    expect(lines[1]).not.toHaveProperty("createdBy");
    expect(fake.calls).toEqual([
      [
        "add_rental_line",
        {
          rental_id: "r1",
          kind: "extra",
          description: "Child seat",
          quantity: 2,
          unit_price: "500",
        },
      ],
      [
        "add_rental_line",
        {
          rental_id: "r1",
          kind: "fee",
          description: "Fee",
          quantity: 1,
          unit_price: "100",
        },
      ],
      [
        "record_rental_payment",
        { rental_id: "r1", amount: "15000", paid_at: AT, reference: "bank-1" },
      ],
      [
        "record_rental_payment",
        { rental_id: "r1", amount: "1", paid_at: null, reference: null },
      ],
      ["list_rental_lines", { rental_id: "r1" }],
    ]);
  });

  it("lists rentals with every filter, and with none", async () => {
    const fake = fakeTransport({ list_rentals: [RENTAL, BLOCK] });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const list = await rentals
      .list({
        status: ["reserved", "checked_out"],
        kind: "rental",
        assetId: ASSET,
        party: CONTACT,
        from: instant(AT),
        to: instant(END),
        pageSize: 10,
      })
      .orThrow();

    await rentals.list().orThrow();

    expect(list.map((rental) => rental.id)).toEqual(["r1", "b1"]);
    expect(fake.calls).toEqual([
      [
        "list_rentals",
        {
          tenant: "o",
          filters: {
            status: ["reserved", "checked_out"],
            kind: "rental",
            assetId: ASSET,
            partyType: "contact",
            partyId: "c1",
            from: AT,
            to: END,
            limit: 10,
          },
        },
      ],
      ["list_rentals", { tenant: "o", filters: {} }],
    ]);
  });

  it("returns empty lists for a null reply", async () => {
    const rentals = createRentals({
      transport: fakeTransport({
        list_rentals: null,
        list_rental_lines: null,
        list_rental_rates: null,
        list_available_rental_assets: null,
      }).transport,
      tenant: "o",
    });

    expect(await rentals.list().orThrow()).toEqual([]);
    expect(await rentals.lines("r1").orThrow()).toEqual([]);
    expect(await rentals.rates().orThrow()).toEqual([]);
    expect(
      await rentals
        .available({ startsAt: instant(AT), endsAt: instant(END) })
        .orThrow(),
    ).toEqual([]);
  });

  it("rejects malformed rows", async () => {
    const rentals = createRentals({
      transport: fakeTransport({
        get_rental: { ...RENTAL, startsAt: null },
        confirm_rental: { ...RENTAL, checkedOutAt: "yesterday" },
        save_rental_rate: { ...RATE, currency: null },
        quote_rental: "cheap",
        add_rental_line: { ...LINE, amount: 10 },
        record_rental_payment: [],
        list_rentals: [1],
        list_rental_lines: "lines",
      }).transport,
      tenant: "o",
    });

    expect((await rentals.get("r1")).ok).toBe(false);
    expect((await rentals.confirm("r1")).ok).toBe(false);
    expect(
      (await rentals.saveRate({ unit: "day", price: money(1n, "EUR") })).ok,
    ).toBe(false);
    expect(
      (
        await rentals.quote({
          assetId: ASSET,
          startsAt: instant(AT),
          endsAt: instant(END),
        })
      ).ok,
    ).toBe(false);
    expect(
      (
        await rentals.addLine({
          rentalId: "r1",
          line: { kind: "fee", description: "x", unitPrice: money(1n, "EUR") },
        })
      ).ok,
    ).toBe(false);
    expect(
      (
        await rentals.recordPayment({
          rentalId: "r1",
          payment: { amount: money(1n, "EUR") },
        })
      ).ok,
    ).toBe(false);
    expect((await rentals.list()).ok).toBe(false);
    expect((await rentals.lines("r1")).ok).toBe(false);
  });

  it("fails without a tenant before calling the database", async () => {
    const fake = fakeTransport({});
    const rentals = createRentals({ transport: fake.transport });
    const period = { startsAt: instant(AT), endsAt: instant(END) };

    expect((await rentals.list()).ok).toBe(false);
    expect((await rentals.rates()).ok).toBe(false);
    expect((await rentals.quote({ assetId: ASSET, ...period })).ok).toBe(false);
    expect((await rentals.available(period)).ok).toBe(false);
    expect((await rentals.block({ assetId: ASSET, ...period })).ok).toBe(false);
    expect(
      (await rentals.saveRate({ unit: "day", price: money(1n, "EUR") })).ok,
    ).toBe(false);
    expect(
      (await rentals.create({ assetId: ASSET, party: CONTACT, ...period })).ok,
    ).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("runs hooks and logs to the logger it gets", async () => {
    const seen: string[] = [];

    const rentals = createRentals({
      transport: fakeTransport({ get_rental: RENTAL }).transport,
      hooks: {
        get: {
          before: (_args, info) => {
            seen.push(`${info.block}.${info.method}`);
          },
        },
      },
      logger: console,
    });

    await rentals.get("r1").orThrow();

    expect(seen).toEqual(["rentals.get"]);
  });
});

describe("rental fields", () => {
  const Fields = v.object({ cost_center: v.pipe(v.string(), v.minLength(2)) });

  it("validates the fields of a create, sends them and parses them back", async () => {
    const fake = fakeTransport({
      create_rental: { ...RENTAL, fields: { cost_center: "ops" } },
      list_rentals: [{ ...RENTAL, fields: { cost_center: "ops" } }],
      get_rental: { ...RENTAL, fields: { cost_center: "x" } },
    });

    const rentals = createRentals({
      transport: fake.transport,
      tenant: "o",
      fields: Fields,
    });

    const input = {
      assetId: ASSET,
      party: CONTACT,
      startsAt: instant(AT),
      endsAt: instant(END),
    };

    const rental = await rentals
      .create({ ...input, fields: { cost_center: "ops" } })
      .orThrow();

    expect(rental.fields.cost_center).toBe("ops");
    expect(fake.calls[0]?.[1]["fields"]).toEqual({ cost_center: "ops" });
    expect(
      await rentals.create({ ...input, fields: { cost_center: "x" } }),
    ).toMatchObject({ ok: false, error: { kind: "validation" } });
    expect(fake.calls).toHaveLength(1);
    expect(
      (await rentals.list().orThrow()).map((row) => row.fields.cost_center),
    ).toEqual(["ops"]);
    expect(await rentals.get("r1")).toMatchObject({
      ok: false,
      error: { kind: "validation" },
    });
  });
});

describe("rental lists", () => {
  it("reads a keyset page of rentals, then its facets and count", async () => {
    const fake = fakeTransport(
      {},
      {
        list_rentals: (args) => {
          // SAFETY: the block always sends its filters as an object.
          const filters = args["filters"] as Record<string, unknown>;

          if (filters["count"] === true) {
            return { value: 4, exact: true };
          }

          if (typeof filters["facet"] === "string") {
            return {
              facet: filters["facet"],
              values: [{ value: "x", count: { value: 2, exact: true } }],
            };
          }

          return { items: [RENTAL], hasMore: false };
        },
      },
    );

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const page = await rentals
      .rentalPage({
        sort: { by: "startsAt", direction: "asc" },
        filters: { status: ["reserved", "quote"] },
      })
      .orThrow();

    await rentals.rentalPage().orThrow();

    const facets = await rentals.rentalFacets({ facets: ["kind"] }).orThrow();
    const count = await rentals.rentalCount().orThrow();
    const refused = await rentals.rentalPage({ filters: { title: ["1"] } });
    const unknown = await rentals.rentalFacets({ facets: ["title"] });

    expect(page.items.map((item) => item.id)).toEqual(["r1"]);
    expect(page.hasMore).toBe(false);
    expect(facets).toEqual([
      {
        facet: "kind",
        values: [{ value: "x", count: { value: 2, exact: true } }],
      },
    ]);
    expect(count).toEqual({ value: 4, exact: true });
    expect(refused.ok).toBe(false);
    expect(unknown.ok).toBe(false);
    expect(fake.calls).toEqual([
      [
        "list_rentals",
        {
          tenant: "o",
          filters: {
            sort: "startsAt",
            direction: "asc",
            status: ["reserved", "quote"],
            paged: true,
          },
        },
      ],
      ["list_rentals", { tenant: "o", filters: { paged: true } }],
      ["list_rentals", { tenant: "o", filters: { facet: "kind" } }],
      ["list_rentals", { tenant: "o", filters: { count: true } }],
    ]);
  });
});

describe("rentals block", () => {
  it("loads a party's rentals through the binding", async () => {
    const fake = fakeTransport({ list_rentals: [RENTAL] });
    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const loaded = await rentalsBinding.get(rentals, CONTACT, undefined);

    expect(loaded.ok).toBe(true);
    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "o",
      filters: { partyType: "contact", partyId: "c1" },
    });
    expect(rentalsBinding.module).toBe("rentals");
  });

  it("declares its manifest and events", () => {
    expect(rentalsBlock.name).toBe("rentals");
    expect(rentalsBlock.sql).toEqual(["rentals"]);
    expect(rentalsBlock.category).toBe("commerce");
    expect(rentalsBlock.create).toBe(createRentals);
    expect(rentalsEvents.types).toContain("rental.line_added");
    expect(rentalsEvents.types).toContain("rental_rate.updated");
    expect(rentalsEvents.types).toContain("rental.invoiced");
    expect(rentalsEvents.types).toHaveLength(12);
  });

  it("validates the inputs", () => {
    expect(
      validate(rentalInputSchema, {
        assetId: ASSET,
        party: CONTACT,
        startsAt: instant(AT),
        endsAt: instant(END),
      }).issues,
    ).toBeUndefined();
    expect(
      validate(rentalInputSchema, { assetId: ASSET }).issues,
    ).toBeDefined();
    expect(
      validate(rentalRateInputSchema, {
        unit: "day",
        price: { amount: 5000n, currency: "EUR" },
      }).issues,
    ).toBeUndefined();
    expect(
      validate(rentalRateInputSchema, {
        unit: "fortnight",
        price: { amount: 5000n, currency: "EUR" },
      }).issues,
    ).toBeDefined();
  });
});

describe("createRentals periodic billing", () => {
  const PERIOD = {
    periodStart: "2027-01-15T08:00:00Z",
    periodEnd: "2027-01-31T23:00:00Z",
    days: 17,
    nominalDays: 31,
    amount: "8226",
  };

  it("creates a rental billed every month from the 1st", async () => {
    const fake = fakeTransport({
      create_rental: {
        ...RENTAL,
        billingInterval: "month",
        billingAnchor: "2027-01-01",
        billedThrough: "2027-01-31T23:00:00Z",
        billedAmount: "8226",
      },
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rental = await rentals
      .create({
        assetId: ASSET,
        party: CONTACT,
        startsAt: instant(AT),
        endsAt: instant(END),
        billingInterval: "month",
        billingAnchor: Temporal.PlainDate.from("2027-01-01"),
      })
      .orThrow();

    expect(fake.calls[0]?.[1]).toMatchObject({
      options: { billingInterval: "month", billingAnchor: "2027-01-01" },
    });
    expect(rental.billingInterval).toBe("month");
    expect(rental.billingAnchor?.toString()).toBe("2027-01-01");
    expect(rental.billedThrough?.toString()).toBe("2027-01-31T23:00:00Z");
    expect(rental.billedAmount).toEqual(money(8226n, "EUR"));
  });

  it("reads a rate's interval and defaults an unknown one to on_close", async () => {
    const fake = fakeTransport({
      save_rental_rate: { ...RATE, billingInterval: "week" },
      list_rental_rates: [{ ...RATE, billingInterval: "fortnight" }],
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const rate = await rentals
      .saveRate({
        unit: "day",
        price: money(5000n, "EUR"),
        billingInterval: "week",
      })
      .orThrow();

    const [listed] = await rentals.rates().orThrow();

    expect(fake.calls[0]?.[1]).toMatchObject({
      item: { billingInterval: "week" },
    });
    expect(rate.billingInterval).toBe("week");
    expect(listed?.billingInterval).toBe("on_close");
  });

  it("runs the billing and reads the periods", async () => {
    const fake = fakeTransport({
      run_rental_billing: {
        proForma: false,
        asOf: "2027-02-01",
        invoices: [
          {
            rentalId: "r1",
            invoiceId: "inv-1",
            amount: "8226",
            currency: "EUR",
            billedThrough: "2027-01-31T23:00:00Z",
            periods: [PERIOD],
          },
        ],
      },
      list_rental_periods: [
        {
          ...PERIOD,
          id: "p1",
          organizationId: "org-1",
          rentalId: "r1",
          currency: "EUR",
          invoiceId: "inv-1",
          createdBy: null,
          createdAt: AT,
        },
      ],
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const run = await rentals
      .bill({ asOf: Temporal.PlainDate.from("2027-02-01"), rentalId: "r1" })
      .orThrow();

    const periods = await rentals.periods("r1").orThrow();

    expect(fake.calls).toEqual([
      [
        "run_rental_billing",
        {
          tenant: "o",
          as_of: "2027-02-01",
          pro_forma: false,
          only_rental: "r1",
        },
      ],
      ["list_rental_periods", { rental_id: "r1" }],
    ]);
    expect(run.asOf.toString()).toBe("2027-02-01");
    expect(run.invoices[0]).toMatchObject({
      rentalId: "r1",
      invoiceId: "inv-1",
      amount: money(8226n, "EUR"),
    });
    expect(run.invoices[0]?.periods[0]).toMatchObject({
      days: 17,
      nominalDays: 31,
      amount: money(8226n, "EUR"),
    });
    expect(periods[0]).toMatchObject({
      id: "p1",
      rentalId: "r1",
      invoiceId: "inv-1",
      amount: money(8226n, "EUR"),
    });
    expect(periods[0]).not.toHaveProperty("createdBy");
  });

  it("previews a run with the defaults", async () => {
    const fake = fakeTransport({
      run_rental_billing: {
        proForma: true,
        asOf: "2027-02-01",
        invoices: [
          {
            rentalId: "r1",
            invoiceId: null,
            amount: "0",
            currency: "EUR",
            billedThrough: null,
            periods: [],
          },
        ],
      },
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const run = await rentals.bill().orThrow();

    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "o",
      as_of: null,
      pro_forma: false,
      only_rental: null,
    });
    expect(run.proForma).toBe(true);
    expect(run.invoices[0]).not.toHaveProperty("invoiceId");
    expect(run.invoices[0]).not.toHaveProperty("billedThrough");
  });

  it("fails a run without its date", async () => {
    const fake = fakeTransport({
      run_rental_billing: { proForma: false, asOf: null, invoices: [] },
    });

    const rentals = createRentals({ transport: fake.transport, tenant: "o" });

    const result = await rentals.bill();

    expect(result.ok).toBe(false);
  });
});
