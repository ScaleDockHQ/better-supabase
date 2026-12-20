import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createRentals, sqlTransport } from "../../src/blocks/rentals/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = [
  "organizations",
  "outbox",
  "audit",
  "subjects",
  "relations",
  "contacts",
  "assets",
  "ledger",
  "rentals",
];

const layout: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["contacts"], {}),
};

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const eur = (amount: bigint) => money(amount, "EUR");

describe.skipIf(!live)("rentals", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("prices, reserves, hands over, charges the return and settles with the deposit", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const ada = await s.user("ada");
      await s.install(MODULES, layout);
      const tenant = await s.organization(owner, { member: ada });
      const transport = sqlTransport(s.sql);
      const rentals = createRentals({ transport, tenant });

      await s.as(owner);

      const renter = await createContacts({ transport })
        .saveCompany({ organizationId: tenant, input: { name: "Acme" } })
        .orThrow();

      const party = { type: "company", id: renter.id };

      const car = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'car', 'Golf AB-12-CD')",
        [tenant],
      );

      const spare = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'car', 'Polo EF-34-GH')",
        [tenant],
      );

      // A day rate for every car, and a cheaper weekly rate.
      const daily = await rentals
        .saveRate({
          assetKind: "car",
          name: "Day",
          unit: "day",
          price: eur(5000n),
          includedUsage: 200,
          usageUnit: "km",
          overagePrice: eur(25n),
          latePrice: eur(1000n),
          graceMinutes: 30,
          fuelPrice: eur(100n),
          deposit: eur(50_000n),
          turnoverMinutes: 60,
        })
        .orThrow();

      await rentals
        .saveRate({
          assetKind: "car",
          name: "Week",
          unit: "week",
          price: eur(25_000n),
          includedUsage: 1400,
          usageUnit: "km",
        })
        .orThrow();

      expect(daily.price).toEqual(eur(5000n));

      const twoDays = await rentals
        .quote({
          assetId: car.id,
          startsAt: at("2027-03-01T09:00:00Z"),
          endsAt: at("2027-03-03T09:00:00Z"),
        })
        .orThrow();

      expect(twoDays).toMatchObject({
        rateName: "Day",
        units: 2,
        amount: eur(10_000n),
        includedUsage: 400,
        available: true,
      });

      // Six days cost more by the day than one week does.
      expect(
        (
          await rentals
            .quote({
              assetId: car.id,
              startsAt: at("2027-03-01T09:00:00Z"),
              endsAt: at("2027-03-07T09:00:00Z"),
            })
            .orThrow()
        ).rateName,
      ).toBe("Week");

      const booked = await rentals
        .create({
          assetId: car.id,
          party,
          startsAt: at("2027-03-01T09:00:00Z"),
          endsAt: at("2027-03-03T09:00:00Z"),
        })
        .orThrow();

      expect(booked).toMatchObject({
        status: "reserved",
        units: 2,
        total: eur(10_000n),
        deposit: eur(50_000n),
      });
      expect(booked.blockedUntil).toEqual(at("2027-03-03T10:00:00Z"));

      // The turnover hour keeps the car from the next renter.
      expect(
        await rentals
          .create({
            assetId: car.id,
            party,
            startsAt: at("2027-03-03T09:30:00Z"),
            endsAt: at("2027-03-04T09:30:00Z"),
          })
          .then(hint),
      ).toBe("RENTAL_OVERLAP");

      const quote = await rentals
        .create({
          assetId: car.id,
          party,
          startsAt: at("2027-03-03T09:30:00Z"),
          endsAt: at("2027-03-04T09:30:00Z"),
          quote: true,
        })
        .orThrow();

      expect(quote.status).toBe("quote");
      expect(await rentals.confirm(quote.id).then(hint)).toBe("RENTAL_OVERLAP");

      await rentals.cancel({ rentalId: quote.id, reason: "Too early" });

      const free = await rentals
        .available({
          kind: "car",
          startsAt: at("2027-03-02T00:00:00Z"),
          endsAt: at("2027-03-02T12:00:00Z"),
        })
        .orThrow();

      expect(free.map((asset) => asset.id)).toEqual([spare.id]);

      const service = await rentals
        .block({
          assetId: spare.id,
          startsAt: at("2027-03-02T00:00:00Z"),
          endsAt: at("2027-03-02T12:00:00Z"),
          reason: "Service",
        })
        .orThrow();

      expect(service).toMatchObject({ kind: "block", status: "reserved" });
      expect(service.party).toBeUndefined();

      await rentals
        .checkOut({
          rentalId: booked.id,
          handover: {
            at: at("2027-03-01T09:05:00Z"),
            meter: 10_000,
            fuel: 100,
          },
        })
        .orThrow();

      await rentals
        .addLine({
          rentalId: booked.id,
          line: {
            kind: "extra",
            description: "Child seat",
            quantity: 2,
            unitPrice: eur(500n),
          },
        })
        .orThrow();

      // Back two hours late, 450 km driven (50 past the allowance), 20 points
      // of fuel short and a scratch.
      const back = await rentals
        .checkIn({
          rentalId: booked.id,
          handover: {
            at: at("2027-03-03T11:00:00Z"),
            meter: 10_450,
            fuel: 80,
            damages: [
              { description: "Scratch on the door", amount: eur(7500n) },
            ],
          },
        })
        .orThrow();

      expect(back.status).toBe("returned");

      const lines = await rentals.lines(booked.id).orThrow();

      expect(lines.map((line) => [line.kind, line.amount.amount])).toEqual([
        ["base", 10_000n],
        ["extra", 1000n],
        ["late", 2000n],
        ["usage", 1250n],
        ["fuel", 2000n],
        ["damage", 7500n],
      ]);

      await s.as(ada);

      expect((await rentals.get(booked.id).orThrow()).status).toBe("returned");
      expect(await rentals.close({ rentalId: booked.id }).then(hint)).toBe(
        "RENTAL_NOT_FOUND",
      );

      await s.as(owner);

      // 23 750 charged; the 50 000 deposit pays it and 26 250 goes back.
      const closed = await rentals.close({ rentalId: booked.id }).orThrow();

      expect(closed).toMatchObject({
        status: "closed",
        total: eur(23_750n),
        balanceDue: eur(0n),
        depositHeld: eur(0n),
      });

      const readings = await s.rows<{ value: string }>(
        "select value::text from better_supabase.asset_meter_readings where asset_id = $1 order by read_at",
        [car.id],
      );

      expect(readings.map((row) => row.value)).toEqual(["10000", "10450"]);

      const events = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where tenant_id = $1 and type like 'rental.%' order by position",
        [tenant],
      );

      expect(events.map((event) => event.type)).toEqual([
        "rental.created",
        "rental.line_added",
        "rental.created",
        "rental.line_added",
        "rental.cancelled",
        "rental.created",
        "rental.started",
        "rental.line_added",
        "rental.line_added",
        "rental.line_added",
        "rental.line_added",
        "rental.line_added",
        "rental.returned",
        "rental.closed",
      ]);
    } finally {
      await s.close();
    }
  });

  it("prices short stays by the night with a minimum stay, and extends them", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install(MODULES, layout);
      const tenant = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const rentals = createRentals({ transport, tenant });

      await s.as(owner);

      const guest = await createContacts({ transport })
        .saveCompany({ organizationId: tenant, input: { name: "Guest" } })
        .orThrow();

      const flat = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'unit', 'Beach flat')",
        [tenant],
      );

      await rentals
        .saveRate({
          assetId: flat.id,
          name: "Summer",
          unit: "night",
          price: eur(15_000n),
          minUnits: 3,
          seasonFrom: Temporal.PlainDate.from("2027-06-01"),
          seasonTo: Temporal.PlainDate.from("2027-08-31"),
          turnoverMinutes: 240,
        })
        .orThrow();

      await rentals
        .saveRate({
          assetId: flat.id,
          name: "Off season",
          unit: "night",
          price: eur(9000n),
        })
        .orThrow();

      // Check in at 15:00, out at 11:00 two days later: two nights, priced as
      // the three-night minimum of the summer rate.
      const stay = await rentals
        .create({
          assetId: flat.id,
          party: { type: "company", id: guest.id },
          startsAt: at("2027-07-10T13:00:00Z"),
          endsAt: at("2027-07-12T09:00:00Z"),
        })
        .orThrow();

      expect(stay).toMatchObject({ unit: "night", units: 3 });
      expect(stay.total).toEqual(eur(45_000n));

      const longer = await rentals
        .extend({ rentalId: stay.id, endsAt: at("2027-07-15T09:00:00Z") })
        .orThrow();

      expect(longer.units).toBe(5);
      expect(longer.total).toEqual(eur(75_000n));

      const october = await rentals
        .quote({
          assetId: flat.id,
          startsAt: at("2027-10-01T13:00:00Z"),
          endsAt: at("2027-10-03T09:00:00Z"),
        })
        .orThrow();

      expect(october).toMatchObject({ rateName: "Off season", units: 2 });

      const fee = await rentals
        .cancel({ rentalId: stay.id, fee: eur(15_000n) })
        .orThrow();

      expect(fee.status).toBe("cancelled");
      expect(fee.balanceDue).toEqual(eur(15_000n));
    } finally {
      await s.close();
    }
  });

  it("bills storage every month through invoices and closes with the remainder", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install([...MODULES, "invoices"], layout);
      const tenant = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const rentals = createRentals({ transport, tenant });

      await s.as(owner);

      const client = await createContacts({ transport })
        .saveCompany({
          organizationId: tenant,
          input: { name: "Classic cars" },
        })
        .orThrow();

      const spot = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'parking_spot', 'Hall B, spot 4')",
        [tenant],
      );

      await rentals
        .saveRate({
          assetKind: "parking_spot",
          name: "Storage",
          unit: "month",
          price: eur(31_000n),
          billingInterval: "month",
        })
        .orThrow();

      // From 15 January to 15 March in UTC, billed on the 1st: two months,
      // 620.00 in all.
      const stored = await rentals
        .create({
          assetId: spot.id,
          party: { type: "company", id: client.id },
          startsAt: at("2027-01-15T00:00:00Z"),
          endsAt: at("2027-03-15T00:00:00Z"),
          billingAnchor: Temporal.PlainDate.from("2027-01-01"),
        })
        .orThrow();

      expect(stored.billingInterval).toBe("month");

      await rentals
        .checkOut({
          rentalId: stored.id,
          handover: { at: at("2027-01-15T00:00:00Z") },
        })
        .orThrow();

      const preview = await rentals
        .bill({ asOf: Temporal.PlainDate.from("2027-02-01"), proForma: true })
        .orThrow();

      expect(preview.proForma).toBe(true);
      expect(preview.invoices[0]?.invoiceId).toBeUndefined();
      expect(preview.invoices[0]?.amount).toEqual(eur(17_000n));
      expect(await rentals.periods(stored.id).orThrow()).toHaveLength(0);

      const run = await rentals
        .bill({ asOf: Temporal.PlainDate.from("2027-03-01") })
        .orThrow();

      expect(run.invoices).toHaveLength(1);
      expect(run.invoices[0]?.invoiceId).toBeDefined();
      expect(run.invoices[0]?.amount).toEqual(eur(48_000n));
      expect(run.invoices[0]?.periods.map((period) => period.days)).toEqual([
        17, 28,
      ]);

      const again = await rentals
        .bill({ asOf: Temporal.PlainDate.from("2027-03-01") })
        .orThrow();

      expect(again.invoices).toHaveLength(0);

      // Closing bills the 14 days of March as the rest of the base charge.
      await rentals
        .checkIn({
          rentalId: stored.id,
          handover: { at: at("2027-03-15T00:00:00Z") },
        })
        .orThrow();

      const closed = await rentals.close({ rentalId: stored.id }).orThrow();

      expect(closed.status).toBe("closed");
      expect(closed.billedAmount).toEqual(eur(62_000n));

      const periods = await rentals.periods(stored.id).orThrow();

      expect(periods.map((period) => period.amount)).toEqual([
        eur(17_000n),
        eur(31_000n),
        eur(14_000n),
      ]);
    } finally {
      await s.close();
    }
  });
});
