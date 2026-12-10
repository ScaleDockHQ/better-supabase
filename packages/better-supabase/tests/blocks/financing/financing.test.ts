import * as v from "valibot";
import { describe, expect, it } from "vitest";

import {
  createFinancing,
  financingAgreementInputSchema,
  financingBinding,
  financingBlock,
  financingEvents,
} from "../../../src/blocks/financing/index.ts";
import { money } from "../../../src/commerce/money.ts";

const AT = "2026-10-22T10:00:00Z";
const CONTACT = { type: "contact", id: "c1" };
const ASSET = "00000000-0000-4000-8000-000000000001";

const AGREEMENT = {
  id: "f1",
  organizationId: "org-1",
  assetId: ASSET,
  partyType: "contact",
  partyId: "c1",
  title: "Van lease",
  kind: "operating_lease",
  status: "active",
  currency: "EUR",
  price: "3000000",
  downPayment: "300000",
  fees: "10000",
  principal: "2710000",
  annualRateBps: 599,
  termMonths: 36,
  balloon: "1000000",
  payment: "60000",
  startsOn: "2026-10-01",
  firstDueOn: "2026-11-01",
  usageAllowance: "15000",
  usageUnit: "km",
  excessPrice: "20",
  startMeter: 120,
  endMeter: "16000",
  outstandingPrincipal: "2650000",
  balanceDue: "60000",
  nextDue: { dueOn: "2026-12-01", amount: "60000" },
  activatedAt: AT,
  endedOn: "2029-10-01",
  endReason: "returned",
  metadata: { plate: "B-1" },
  fields: { cost_center: "ops" },
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const DRAFT = {
  ...AGREEMENT,
  id: "f2",
  assetId: null,
  kind: "loan",
  status: "draft",
  usageAllowance: null,
  usageUnit: undefined,
  startMeter: "",
  endMeter: "not a number",
  nextDue: null,
  activatedAt: null,
  endedOn: null,
  endReason: null,
  metadata: null,
  fields: null,
  createdBy: null,
};

const QUOTE_INSTALLMENT = {
  sequence: 1,
  kind: "regular",
  dueOn: "2026-11-01",
  amount: "60000",
  principal: "50000",
  interest: "10000",
  balanceAfter: "2660000",
};

const INSTALLMENT = {
  ...QUOTE_INSTALLMENT,
  id: "i1",
  status: "posted",
  transactionId: "t1",
  postedAt: AT,
  currency: "EUR",
};

const QUOTE = {
  kind: "loan",
  principal: "2710000",
  payment: "60000",
  balloon: "0",
  firstDueOn: "2026-11-01",
  totalInterest: "100000",
  totalPayable: "3110000",
  installments: [QUOTE_INSTALLMENT],
};

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(results: Record<string, unknown>) {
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

        const found = results[fn];

        if (typeof found !== "function") {
          return Promise.resolve(found);
        }

        // SAFETY: a function result in the table is a `Handler`.
        const handler = found as Handler;

        return Promise.resolve(handler({ ...args }));
      },
    },
  };
}

const validate = (
  schema: { "~standard": { validate: (value: unknown) => unknown } },
  value: unknown,
) =>
  // SAFETY: the entity schemas validate synchronously.
  schema["~standard"].validate(value) as { issues?: unknown[] };

const EUR = (amount: bigint) => money(amount, "EUR");

describe("createFinancing", () => {
  it("quotes terms with every optional amount and date", async () => {
    const fake = fakeTransport({ quote_financing: QUOTE });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const quote = await financing
      .quote({
        kind: "hire_purchase",
        price: EUR(3_000_000n),
        downPayment: EUR(300_000n),
        fees: EUR(10_000n),
        annualRateBps: 599,
        termMonths: 36,
        balloon: EUR(500_000n),
        startsOn: Temporal.PlainDate.from("2026-10-01"),
        firstDueOn: Temporal.PlainDate.from("2026-11-01"),
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "quote_financing",
        {
          tenant: "org-1",
          terms: {
            kind: "hire_purchase",
            price: "3000000",
            annualRateBps: 599,
            termMonths: 36,
            downPayment: "300000",
            fees: "10000",
            balloon: "500000",
            startsOn: "2026-10-01",
            firstDueOn: "2026-11-01",
          },
        },
      ],
    ]);
    expect(quote).toMatchObject({
      kind: "loan",
      principal: EUR(2_710_000n),
      payment: EUR(60_000n),
      balloon: EUR(0n),
      totalInterest: EUR(100_000n),
      totalPayable: EUR(3_110_000n),
    });
    expect(quote.firstDueOn.toString()).toBe("2026-11-01");
    expect(quote.installments).toHaveLength(1);

    const [first] = quote.installments;

    expect(first).toMatchObject({
      sequence: 1,
      kind: "regular",
      amount: EUR(60_000n),
      principal: EUR(50_000n),
      interest: EUR(10_000n),
      balanceAfter: EUR(2_660_000n),
    });
    expect(first?.dueOn.toString()).toBe("2026-11-01");
    expect(first).not.toHaveProperty("id");
    expect(first).not.toHaveProperty("status");
    expect(first).not.toHaveProperty("transactionId");
    expect(first).not.toHaveProperty("postedAt");
  });

  it("defaults a quote to a loan and sends only the terms it gets", async () => {
    const fake = fakeTransport({
      quote_financing: { ...QUOTE, installments: null },
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const quote = await financing
      .quote({ price: EUR(100_000n), annualRateBps: 0, termMonths: 12 })
      .orThrow();

    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      terms: {
        kind: "loan",
        price: "100000",
        annualRateBps: 0,
        termMonths: 12,
      },
    });
    expect(quote.installments).toEqual([]);
  });

  it("rejects an amount in another currency before calling the database", async () => {
    const fake = fakeTransport({});

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const quoted = await financing.quote({
      price: EUR(100_000n),
      fees: money(1n, "USD"),
      annualRateBps: 0,
      termMonths: 12,
    });

    const created = await financing.create({
      party: CONTACT,
      kind: "operating_lease",
      price: EUR(100_000n),
      annualRateBps: 0,
      termMonths: 12,
      excessPrice: money(1n, "USD"),
    });

    expect(quoted.ok ? undefined : quoted.error).toMatchObject({
      kind: "invalid_input",
      hint: "FINANCING_TERMS_INVALID",
    });
    expect(created.ok ? undefined : created.error.hint).toBe(
      "FINANCING_TERMS_INVALID",
    );
    expect(fake.calls).toEqual([]);
  });

  it("creates an agreement with every term and parses every field", async () => {
    const fake = fakeTransport({ create_financing_agreement: AGREEMENT });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const agreement = await financing
      .create({
        party: CONTACT,
        kind: "operating_lease",
        assetId: ASSET,
        price: EUR(3_000_000n),
        downPayment: EUR(300_000n),
        fees: EUR(10_000n),
        annualRateBps: 599,
        termMonths: 36,
        balloon: EUR(1_000_000n),
        startsOn: Temporal.PlainDate.from("2026-10-01"),
        firstDueOn: Temporal.PlainDate.from("2026-11-01"),
        usageAllowance: 15_000,
        usageUnit: "km",
        excessPrice: EUR(20n),
        title: "Van lease",
        metadata: { plate: "B-1" },
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "create_financing_agreement",
        {
          tenant: "org-1",
          party_type: "contact",
          party_id: "c1",
          terms: {
            kind: "operating_lease",
            price: "3000000",
            annualRateBps: 599,
            termMonths: 36,
            downPayment: "300000",
            fees: "10000",
            balloon: "1000000",
            startsOn: "2026-10-01",
            firstDueOn: "2026-11-01",
            currency: "EUR",
            assetId: ASSET,
            usageAllowance: 15_000,
            usageUnit: "km",
            excessPrice: "20",
            title: "Van lease",
            metadata: { plate: "B-1" },
          },
        },
      ],
    ]);
    expect(agreement).toMatchObject({
      id: "f1",
      organizationId: "org-1",
      assetId: ASSET,
      party: CONTACT,
      title: "Van lease",
      kind: "operating_lease",
      status: "active",
      price: EUR(3_000_000n),
      downPayment: EUR(300_000n),
      fees: EUR(10_000n),
      principal: EUR(2_710_000n),
      annualRateBps: 599,
      termMonths: 36,
      balloon: EUR(1_000_000n),
      payment: EUR(60_000n),
      usageAllowance: 15_000,
      usageUnit: "km",
      excessPrice: EUR(20n),
      startMeter: 120,
      endMeter: 16_000,
      outstandingPrincipal: EUR(2_650_000n),
      balanceDue: EUR(60_000n),
      endReason: "returned",
      metadata: { plate: "B-1" },
      fields: { cost_center: "ops" },
      createdBy: "u1",
    });
    expect(agreement.startsOn.toString()).toBe("2026-10-01");
    expect(agreement.firstDueOn.toString()).toBe("2026-11-01");
    expect(agreement.nextDue?.dueOn.toString()).toBe("2026-12-01");
    expect(agreement.nextDue?.amount).toEqual(EUR(60_000n));
    expect(agreement.activatedAt?.toString()).toBe(AT);
    expect(agreement.endedOn?.toString()).toBe("2029-10-01");
    expect(agreement.createdAt.toString()).toBe(AT);
    expect(agreement.updatedAt.toString()).toBe(AT);
  });

  it("creates a loan with the fewest terms and leaves out what a draft lacks", async () => {
    const fake = fakeTransport({ create_financing_agreement: DRAFT });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const agreement = await financing
      .create({
        party: CONTACT,
        kind: "loan",
        price: EUR(3_000_000n),
        annualRateBps: 599,
        termMonths: 36,
      })
      .orThrow();

    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      party_type: "contact",
      party_id: "c1",
      terms: {
        kind: "loan",
        price: "3000000",
        annualRateBps: 599,
        termMonths: 36,
        currency: "EUR",
      },
    });
    expect(agreement.metadata).toEqual({});
    expect(agreement.fields).toEqual({});

    for (const key of [
      "assetId",
      "usageAllowance",
      "usageUnit",
      "startMeter",
      "endMeter",
      "nextDue",
      "activatedAt",
      "endedOn",
      "endReason",
      "createdBy",
    ]) {
      expect(agreement).not.toHaveProperty(key);
    }
  });

  it("reads metadata that is an array or a scalar as empty", async () => {
    const fake = fakeTransport({
      get_financing_agreement: (args: Record<string, unknown>) => ({
        ...DRAFT,
        metadata: args["agreement_id"] === "array" ? [1] : "text",
      }),
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect((await financing.get("array").orThrow()).metadata).toEqual({});
    expect((await financing.get("text").orThrow()).metadata).toEqual({});
  });

  it("activates, settles, completes, terminates and reads agreements", async () => {
    const fake = fakeTransport({
      activate_financing_agreement: AGREEMENT,
      settle_financing_agreement: { ...AGREEMENT, status: "settled" },
      complete_financing_agreement: { ...AGREEMENT, status: "completed" },
      terminate_financing_agreement: { ...AGREEMENT, status: "terminated" },
      get_financing_agreement: AGREEMENT,
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    await financing.activate({ agreementId: "f1", startMeter: 120 }).orThrow();
    await financing.activate({ agreementId: "f1" }).orThrow();

    const settled = await financing
      .settle({
        agreementId: "f1",
        on: Temporal.PlainDate.from("2027-06-30"),
        fee: EUR(5000n),
      })
      .orThrow();

    await financing.settle({ agreementId: "f1" }).orThrow();

    const completed = await financing
      .complete({ agreementId: "f1", endMeter: 16_000, purchase: true })
      .orThrow();

    await financing.complete({ agreementId: "f1" }).orThrow();

    const terminated = await financing
      .terminate({ agreementId: "f1", reason: "default" })
      .orThrow();

    await financing.terminate({ agreementId: "f1" }).orThrow();

    const read = await financing.get("f1").orThrow();

    expect(settled.status).toBe("settled");
    expect(completed.status).toBe("completed");
    expect(terminated.status).toBe("terminated");
    expect(read.id).toBe("f1");
    expect(fake.calls).toEqual([
      [
        "activate_financing_agreement",
        { agreement_id: "f1", start_meter: 120 },
      ],
      [
        "activate_financing_agreement",
        { agreement_id: "f1", start_meter: null },
      ],
      [
        "settle_financing_agreement",
        { agreement_id: "f1", settles_on: "2027-06-30", fee: "5000" },
      ],
      [
        "settle_financing_agreement",
        { agreement_id: "f1", settles_on: null, fee: "0" },
      ],
      [
        "complete_financing_agreement",
        { agreement_id: "f1", end_meter: 16_000, purchase: true },
      ],
      [
        "complete_financing_agreement",
        { agreement_id: "f1", end_meter: null, purchase: false },
      ],
      [
        "terminate_financing_agreement",
        { agreement_id: "f1", reason: "default" },
      ],
      ["terminate_financing_agreement", { agreement_id: "f1", reason: null }],
      ["get_financing_agreement", { agreement_id: "f1" }],
    ]);
  });

  it("posts due installments, records payments and quotes a payoff", async () => {
    const fake = fakeTransport({
      post_due_installments: 4,
      record_financing_payment: {
        transactionId: "t2",
        agreementId: "f1",
        amount: "60000",
        currency: "EUR",
        balanceDue: "0",
      },
      quote_financing_payoff: {
        agreementId: "f1",
        payoffOn: "2027-06-30",
        currency: "EUR",
        arrears: "60000",
        outstandingPrincipal: "2400000",
        accruedInterest: "3000",
        fee: "5000",
        total: "2468000",
      },
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const posted = await financing
      .postDueInstallments({
        through: Temporal.PlainDate.from("2026-12-31"),
        maxRows: 50,
      })
      .orThrow();

    await financing.postDueInstallments().orThrow();

    const payment = await financing
      .recordPayment({
        agreementId: "f1",
        payment: {
          amount: EUR(60_000n),
          paidAt: Temporal.Instant.from(AT),
          reference: "bank-1",
        },
      })
      .orThrow();

    await financing
      .recordPayment({ agreementId: "f1", payment: { amount: EUR(1n) } })
      .orThrow();

    const payoff = await financing
      .payoff({
        agreementId: "f1",
        on: Temporal.PlainDate.from("2027-06-30"),
        fee: EUR(5000n),
      })
      .orThrow();

    await financing.payoff({ agreementId: "f1" }).orThrow();

    expect(posted).toBe(4);
    expect(payment).toEqual({
      transactionId: "t2",
      agreementId: "f1",
      amount: EUR(60_000n),
      balanceDue: EUR(0n),
    });
    expect(payoff).toMatchObject({
      agreementId: "f1",
      arrears: EUR(60_000n),
      outstandingPrincipal: EUR(2_400_000n),
      accruedInterest: EUR(3000n),
      fee: EUR(5000n),
      total: EUR(2_468_000n),
    });
    expect(payoff.payoffOn.toString()).toBe("2027-06-30");
    expect(fake.calls).toEqual([
      [
        "post_due_installments",
        { tenant: "org-1", through: "2026-12-31", max_rows: 50 },
      ],
      [
        "post_due_installments",
        { tenant: "org-1", through: null, max_rows: null },
      ],
      [
        "record_financing_payment",
        {
          agreement_id: "f1",
          amount: "60000",
          paid_at: AT,
          reference: "bank-1",
        },
      ],
      [
        "record_financing_payment",
        { agreement_id: "f1", amount: "1", paid_at: null, reference: null },
      ],
      [
        "quote_financing_payoff",
        { agreement_id: "f1", payoff_on: "2027-06-30", fee: "5000" },
      ],
      [
        "quote_financing_payoff",
        { agreement_id: "f1", payoff_on: null, fee: "0" },
      ],
    ]);
  });

  it("lists agreements with every filter, and without any", async () => {
    const fake = fakeTransport({
      list_financing_agreements: [AGREEMENT, DRAFT],
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const list = await financing
      .list({
        status: ["active", "draft"],
        kind: "loan",
        assetId: ASSET,
        party: CONTACT,
        pageSize: 10,
      })
      .orThrow();

    await financing.list().orThrow();

    expect(list.map((item) => item.id)).toEqual(["f1", "f2"]);
    expect(fake.calls).toEqual([
      [
        "list_financing_agreements",
        {
          tenant: "org-1",
          filters: {
            status: ["active", "draft"],
            kind: "loan",
            assetId: ASSET,
            partyType: "contact",
            partyId: "c1",
            limit: 10,
          },
        },
      ],
      ["list_financing_agreements", { tenant: "org-1", filters: {} }],
    ]);
  });

  it("lists an agreement's installments in order", async () => {
    const fake = fakeTransport({
      list_financing_installments: [
        INSTALLMENT,
        {
          ...QUOTE_INSTALLMENT,
          id: "i2",
          sequence: 2,
          kind: "balloon",
          status: "scheduled",
          transactionId: null,
          postedAt: null,
          currency: "EUR",
        },
      ],
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const [posted, scheduled] = await financing.installments("f1").orThrow();

    expect(fake.calls).toEqual([
      ["list_financing_installments", { agreement_id: "f1" }],
    ]);
    expect(posted).toMatchObject({
      id: "i1",
      sequence: 1,
      status: "posted",
      transactionId: "t1",
      amount: EUR(60_000n),
    });
    expect(posted?.postedAt?.toString()).toBe(AT);
    expect(scheduled).toMatchObject({
      id: "i2",
      kind: "balloon",
      status: "scheduled",
    });
    expect(scheduled).not.toHaveProperty("transactionId");
    expect(scheduled).not.toHaveProperty("postedAt");
  });

  it("rejects malformed rows and a missing count", async () => {
    const financing = createFinancing({
      transport: fakeTransport({
        post_due_installments: "many",
        get_financing_agreement: { ...AGREEMENT, currency: null },
        list_financing_installments: [{ ...INSTALLMENT, dueOn: null }],
        list_financing_agreements: "nope",
        record_financing_payment: null,
        quote_financing_payoff: { agreementId: "f1" },
        quote_financing: { ...QUOTE, installments: "none" },
        activate_financing_agreement: { ...AGREEMENT, createdAt: null },
      }).transport,
      tenant: "org-1",
    });

    expect((await financing.postDueInstallments()).ok).toBe(false);
    expect((await financing.get("f1")).ok).toBe(false);
    expect((await financing.installments("f1")).ok).toBe(false);
    expect((await financing.list()).ok).toBe(false);
    expect(
      (
        await financing.recordPayment({
          agreementId: "f1",
          payment: { amount: EUR(1n) },
        })
      ).ok,
    ).toBe(false);
    expect((await financing.payoff({ agreementId: "f1" })).ok).toBe(false);
    expect(
      (
        await financing.quote({
          price: EUR(1n),
          annualRateBps: 0,
          termMonths: 1,
        })
      ).ok,
    ).toBe(false);
    expect((await financing.activate({ agreementId: "f1" })).ok).toBe(false);
  });

  it("fails without a tenant", async () => {
    const fake = fakeTransport({});
    const financing = createFinancing({ transport: fake.transport });

    expect((await financing.list()).ok).toBe(false);
    expect((await financing.postDueInstallments()).ok).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("runs hooks and logs to the logger it gets", async () => {
    const seen: string[] = [];

    const financing = createFinancing({
      transport: fakeTransport({ get_financing_agreement: AGREEMENT })
        .transport,
      schema: "api",
      hooks: {
        get: {
          before: (_args, info) => {
            seen.push(info.method);
          },
        },
      },
      logger: console,
    });

    await financing.get("f1").orThrow();

    expect(seen).toEqual(["get"]);
  });
});

describe("financing agreement lists", () => {
  it("reads a keyset page of agreements, then its facets and count", async () => {
    const fake = fakeTransport({
      list_financing_agreements: (args: Record<string, unknown>) => {
        // SAFETY: the list functions always send a filters object.
        const filters = args["filters"] as Record<string, unknown>;

        if (filters["facet"] !== undefined) {
          return {
            facet: filters["facet"],
            values: [{ value: "active", count: { value: 2, exact: true } }],
          };
        }

        if (filters["count"] === true) {
          return { value: 7, exact: false };
        }

        return { items: [AGREEMENT], hasMore: false };
      },
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const page = await financing
      .financingAgreementPage({
        sort: { by: "startsOn", direction: "asc" },
        filters: { status: ["active", "draft"] },
      })
      .orThrow();

    await financing.financingAgreementPage().orThrow();

    const refused = await financing.financingAgreementPage({
      filters: { price: ["1"] },
    });

    const facets = await financing
      .financingAgreementFacets({ facets: ["status"] })
      .orThrow();

    const count = await financing.financingAgreementCount().orThrow();

    expect(page.items.map((item) => item.id)).toEqual(["f1"]);
    expect(page.hasMore).toBe(false);
    expect(fake.calls[0]).toEqual([
      "list_financing_agreements",
      {
        tenant: "org-1",
        filters: {
          sort: "startsOn",
          direction: "asc",
          status: ["active", "draft"],
          paged: true,
        },
      },
    ]);
    expect(refused.ok).toBe(false);
    expect(facets[0]?.facet).toBe("status");
    expect(facets[0]?.values[0]?.count).toEqual({ value: 2, exact: true });
    expect(count).toEqual({ value: 7, exact: false });
  });
});

describe("financing block", () => {
  it("loads a party's agreements through the record binding", async () => {
    const fake = fakeTransport({ list_financing_agreements: [AGREEMENT] });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
    });

    const loaded = await financingBinding.get(financing, CONTACT, undefined);

    expect(loaded.ok).toBe(true);
    expect(fake.calls[0]?.[1]).toMatchObject({
      filters: { partyType: "contact", partyId: "c1" },
    });
    expect(financingBlock.name).toBe("financing");
    expect(financingBlock.sql).toEqual(["financing"]);
    expect(financingEvents.types).toContain("financing_agreement.charged");
    expect(financingEvents.types).toContain("financing_agreement.paid");
  });

  it("validates the inputs", () => {
    expect(
      validate(financingAgreementInputSchema, {
        party: CONTACT,
        kind: "loan",
        price: { amount: 100_000n, currency: "EUR" },
        annualRateBps: 599,
        termMonths: 36,
      }).issues,
    ).toBeUndefined();
    expect(
      validate(financingAgreementInputSchema, {
        party: CONTACT,
        kind: "lease",
        price: { amount: 100_000n, currency: "EUR" },
        annualRateBps: 599,
        termMonths: 0,
      }).issues,
    ).toBeDefined();
  });
});

describe("financing agreement fields", () => {
  const Fields = v.object({ cost_center: v.pipe(v.string(), v.minLength(2)) });

  const INPUT = {
    party: CONTACT,
    kind: "loan" as const,
    price: EUR(100_000n),
    annualRateBps: 0,
    termMonths: 12,
  };

  it("validates the fields of a create, sends them and parses them back", async () => {
    const fake = fakeTransport({
      create_financing_agreement: AGREEMENT,
      list_financing_agreements: (args: Record<string, unknown>) =>
        // SAFETY: the list functions always send a filters object.
        (args["filters"] as Record<string, unknown>)["paged"] === true
          ? { items: [{ ...AGREEMENT, fields: { cost_center: "x" } }] }
          : [AGREEMENT],
      get_financing_agreement: { ...AGREEMENT, fields: { cost_center: "x" } },
    });

    const financing = createFinancing({
      transport: fake.transport,
      tenant: "org-1",
      fields: Fields,
    });

    const agreement = await financing
      .create({ ...INPUT, fields: { cost_center: "ops" } })
      .orThrow();

    expect(agreement.fields.cost_center).toBe("ops");
    expect(fake.calls[0]?.[1]["fields"]).toEqual({ cost_center: "ops" });
    expect(
      await financing.create({ ...INPUT, fields: { cost_center: "x" } }),
    ).toMatchObject({ ok: false, error: { kind: "validation" } });
    expect(fake.calls).toHaveLength(1);
    expect(
      (await financing.list().orThrow()).map((row) => row.fields.cost_center),
    ).toEqual(["ops"]);
    expect(await financing.get("f1")).toMatchObject({
      ok: false,
      error: { kind: "validation" },
    });
    expect(await financing.financingAgreementPage()).toMatchObject({
      ok: false,
      error: { kind: "validation" },
    });
  });

  it("leaves fields out of the call without a schema", async () => {
    const fake = fakeTransport({ create_financing_agreement: DRAFT });

    const agreement = await createFinancing({
      transport: fake.transport,
      tenant: "o",
    })
      .create(INPUT)
      .orThrow();

    expect(agreement.fields).toEqual({});
    expect(fake.calls[0]?.[1]).not.toHaveProperty("fields");
  });
});
