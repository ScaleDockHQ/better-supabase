import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import type {
  Payment,
  PaymentEvent,
  PaymentProvider,
  PaymentProviderV2,
  SavedCharge,
} from "../../../src/commerce/payments.ts";

import {
  createSubscriptions,
  subscriptionInputSchema,
  subscriptionPlanInputSchema,
  subscriptionsBinding,
  subscriptionsBlock,
  subscriptionsEvents,
} from "../../../src/blocks/subscriptions/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";
const SUB_ID = "00000000-0000-4000-8000-0000000000a1";
const PLAN_ID = "00000000-0000-4000-8000-0000000000b1";
const PERIOD_ID = "00000000-0000-4000-8000-0000000000c1";
const INVOICE_ID = "00000000-0000-4000-8000-0000000000d1";

type Handler = (args: Record<string, unknown>) => unknown;

const PLAN = {
  id: PLAN_ID,
  organizationId: "org-1",
  code: "gold",
  name: "Gold",
  description: "All features",
  currency: "EUR",
  price: "2000",
  intervalUnit: "month",
  intervalCount: 1,
  billingMode: "prepaid",
  alignToPeriodStart: true,
  graceDays: 3,
  closeAfterDays: 30,
  termsDays: 14,
  active: true,
  prices: [{ pricelist: "uk", currency: "GBP", price: "1800" }],
  metadata: { tier: 1 },
  createdAt: AT,
  updatedAt: AT,
};

const BARE_PLAN = {
  ...PLAN,
  description: null,
  closeAfterDays: null,
  termsDays: null,
  prices: null,
  metadata: null,
};

const SUB = {
  id: SUB_ID,
  organizationId: "org-1",
  planId: PLAN_ID,
  partyType: "company",
  partyId: "c1",
  partyRole: "contact",
  title: "Gold",
  status: "active",
  currency: "EUR",
  pricelist: "",
  billingMode: "prepaid",
  intervalUnit: "month",
  intervalCount: 1,
  alignToPeriodStart: false,
  startDate: "2026-10-01",
  anchorDate: "2026-10-01",
  periodNo: 1,
  nextInvoiceDate: "2026-11-01",
  endDate: "2027-01-31",
  pausedAt: AT,
  resumesOn: "2026-12-01",
  closedAt: AT,
  closeReason: "moved",
  inException: true,
  exceptionReason: "card_declined",
  exceptionSince: AT,
  autopay: true,
  customerRef: "cus_1",
  paymentMethodRef: "pm_1",
  mandateRef: "MND-1",
  recurringAmount: "2000",
  metadata: { a: 1 },
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const BARE_SUB = {
  ...SUB,
  partyRole: "company",
  nextInvoiceDate: null,
  endDate: null,
  pausedAt: null,
  resumesOn: null,
  closedAt: null,
  closeReason: null,
  inException: false,
  exceptionReason: null,
  exceptionSince: null,
  autopay: false,
  customerRef: null,
  paymentMethodRef: null,
  mandateRef: null,
  metadata: null,
  createdBy: null,
  fields: { crm_id: "x" },
};

const PERIOD = {
  id: PERIOD_ID,
  subscriptionId: SUB_ID,
  periodNo: 1,
  periodStart: "2026-10-01",
  periodEnd: "2026-11-01",
  nominalDays: 31,
  invoiceId: INVOICE_ID,
  recurringAmount: "2000",
  amount: "2000",
  currency: "EUR",
  invoicedOn: "2026-10-01",
  chargeStatus: "retry",
  attempts: 1,
  nextAttemptAt: AT,
  paymentRef: "pi_1",
  failureReason: "card_declined",
  paidAt: AT,
};

const BARE_PERIOD = {
  ...PERIOD,
  invoiceId: null,
  invoicedOn: null,
  nextAttemptAt: null,
  paymentRef: null,
  failureReason: null,
  paidAt: null,
  chargeStatus: "succeeded",
};

const DUE = {
  periodId: PERIOD_ID,
  subscriptionId: SUB_ID,
  invoiceId: INVOICE_ID,
  amount: "2000",
  currency: "EUR",
  attempt: 1,
  customerRef: "cus_1",
  paymentMethodRef: "pm_1",
  periodStart: "2026-10-01",
  periodEnd: "2026-11-01",
  title: "Gold",
};

const CHANGE = {
  id: "ch1",
  subscriptionId: SUB_ID,
  kind: "upsell",
  effectiveOn: "2026-10-15",
  status: "applied",
  payload: { a: 1 },
  amount: "1000",
  currency: "EUR",
  invoiceId: INVOICE_ID,
  createdAt: AT,
  appliedAt: AT,
};

const raise = (hint: string) => () => {
  throw Object.assign(new Error(hint), { code: "P0001", hint });
};

function router(handlers: Record<string, Handler>) {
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

        const handler = handlers[fn];

        if (!handler) {
          return Promise.reject(new Error(`no handler for ${fn}`));
        }

        try {
          return Promise.resolve(handler({ ...args }));
        } catch (error) {
          return Promise.reject(error);
        }
      },
    },
  };
}

const payment = (overrides: Partial<Payment> = {}): Payment => ({
  id: "pi_1",
  provider: "fake",
  status: "succeeded",
  amount: money(2000n, "EUR"),
  captured: money(2000n, "EUR"),
  refunded: money(0n, "EUR"),
  reference: PERIOD_ID,
  metadata: {},
  ...overrides,
});

function fakeProvider(charge: () => AsyncResult<SavedCharge>) {
  const chargeSavedMethod =
    vi.fn<PaymentProviderV2["chargeSavedMethod"]>(charge);

  const mandate = {
    id: "md_1",
    provider: "fake",
    scheme: "sepa_core",
    status: "active",
    reference: "MND-1",
    customer: "cus_1",
    paymentMethodId: "pm_1",
    signedOn: Temporal.PlainDate.from("2026-10-01"),
    sequence: "FRST",
    preNotificationDays: 14,
  } as const;

  const method = {
    id: "pm_1",
    provider: "fake",
    customer: "cus_1",
    type: "sepa_debit",
    last4: "3000",
    isDefault: true,
  } as const;

  const provider: PaymentProviderV2 = {
    apiVersion: 2,
    name: "fake",
    createPayment: () => AsyncResult.ok(payment()),
    capture: () => AsyncResult.ok(payment()),
    refund: () =>
      AsyncResult.ok({
        id: "re_1",
        paymentId: "pi_1",
        amount: money(2000n, "EUR"),
        status: "succeeded",
      }),
    parseWebhook: () => AsyncResult.ok([]),
    createMandate: () => AsyncResult.ok(mandate),
    listPaymentMethods: () => AsyncResult.ok([method]),
    setDefaultMethod: () => AsyncResult.ok(method),
    chargeSavedMethod,
  };

  return { provider, chargeSavedMethod };
}

const succeeded = (): AsyncResult<SavedCharge> =>
  AsyncResult.ok({ payment: payment(), attempt: 1 });

const event = (overrides: Partial<PaymentEvent> = {}): PaymentEvent => ({
  id: "evt_1",
  type: "payment.succeeded",
  paymentId: "pi_1",
  reference: PERIOD_ID,
  occurredAt: Temporal.Instant.from(AT),
  ...overrides,
});

const base = (handlers: Record<string, Handler>) => {
  const found = router(handlers);

  return {
    ...found,
    subs: createSubscriptions({ transport: found.transport, tenant: "org-1" }),
  };
};

describe("createSubscriptions plans and lifecycle", () => {
  it("saves a plan, prices it elsewhere and lists plans", async () => {
    const { calls, subs } = base({
      save_subscription_plan: () => PLAN,
      set_subscription_plan_price: () => BARE_PLAN,
      list_subscription_plans: () => [PLAN, BARE_PLAN],
    });

    const saved = await subs
      .savePlan({
        id: PLAN_ID,
        code: "gold",
        name: "Gold",
        description: "All features",
        price: money(2000n, "EUR"),
        intervalUnit: "month",
        intervalCount: 1,
        billingMode: "prepaid",
        alignToPeriodStart: true,
        graceDays: 3,
        closeAfterDays: 30,
        termsDays: 14,
        active: true,
        metadata: { tier: 1 },
      })
      .orThrow();

    expect(saved.price).toEqual(money(2000n, "EUR"));
    expect(saved.prices[0]?.price).toEqual(money(1800n, "GBP"));
    expect(saved.closeAfterDays).toBe(30);
    expect(saved.termsDays).toBe(14);
    expect(calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      item: { id: PLAN_ID, price: "2000", currency: "EUR", graceDays: 3 },
    });

    const bare = await subs
      .setPlanPrice({ planId: PLAN_ID, price: money(1800n, "GBP") })
      .orThrow();

    expect(bare.prices).toEqual([]);
    expect(bare.description).toBeUndefined();
    expect(bare.closeAfterDays).toBeUndefined();
    expect(calls[1]?.[1]).toEqual({
      plan_id: PLAN_ID,
      pricelist: "",
      currency: "GBP",
      price: "1800",
    });

    await subs.setPlanPrice({
      planId: PLAN_ID,
      pricelist: "uk",
      price: money(1800n, "GBP"),
    });

    expect(calls[2]?.[1]["pricelist"]).toBe("uk");
    expect(await subs.plans().orThrow()).toHaveLength(2);
    expect(calls[3]?.[1]).toEqual({ tenant: "org-1", include_inactive: false });

    await subs.plans({ includeInactive: true });

    expect(calls[4]?.[1]["include_inactive"]).toBe(true);
  });

  it("creates a subscription with add-ons and extra fields", async () => {
    const { calls, subs } = base({
      create_subscription: () => SUB,
      get_subscription: () => BARE_SUB,
    });

    const created = await subs
      .create({
        planId: PLAN_ID,
        party: { type: "company", id: "c1" },
        partyRole: "contact",
        title: "Gold",
        startDate: Temporal.PlainDate.from("2026-10-01"),
        endDate: Temporal.PlainDate.from("2027-01-31"),
        currency: "EUR",
        pricelist: "uk",
        quantity: 2,
        addons: [
          { description: "Seat", unitPrice: money(500n, "EUR") },
          { description: "Setup", quantity: 3, unitPrice: money(100n, "EUR") },
        ],
        autopay: true,
        customerRef: "cus_1",
        paymentMethodRef: "pm_1",
        mandateRef: "MND-1",
        metadata: { a: 1 },
      })
      .orThrow();

    expect(created).toMatchObject({
      id: SUB_ID,
      party: { type: "company", id: "c1" },
      partyRole: "contact",
      recurringAmount: money(2000n, "EUR"),
      status: "active",
      inException: true,
      autopay: true,
      customerRef: "cus_1",
      endDate: Temporal.PlainDate.from("2027-01-31"),
    });
    expect(created.startDate.toString()).toBe("2026-10-01");
    expect(created.fields).toEqual({});
    expect(calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      plan_id: PLAN_ID,
      party_type: "company",
      party_id: "c1",
      options: {
        startDate: "2026-10-01",
        endDate: "2027-01-31",
        addons: [
          { description: "Seat", quantity: 1, unitPrice: "500" },
          { description: "Setup", quantity: 3, unitPrice: "100" },
        ],
      },
    });

    const bare = await subs.get(SUB_ID).orThrow();

    expect(bare).toMatchObject({
      partyRole: "company",
      inException: false,
      autopay: false,
    });
    expect(bare.nextInvoiceDate).toBeUndefined();
    expect(bare.customerRef).toBeUndefined();
    expect(bare.metadata).toEqual({});
    expect(bare.fields).toEqual({ crm_id: "x" });

    const typed = createSubscriptions({
      transport: fieldsTransport({
        create_subscription: () => ({ ...BARE_SUB, fields: { crm_id: "x" } }),
      }),
      tenant: "org-1",
      fields: v.object({ crm_id: v.string() }),
    });

    const row = await typed
      .create({
        planId: PLAN_ID,
        party: { type: "company", id: "c1" },
        fields: { crm_id: "x" },
      })
      .orThrow();

    expect(row.fields.crm_id).toBe("x");
    expect(
      (
        await typed.create({
          planId: PLAN_ID,
          party: { type: "company", id: "c1" },
          fields: { crm_id: 3 },
        })
      ).ok,
    ).toBe(false);
  });

  it("moves a subscription through its lifecycle", async () => {
    const { calls, subs } = base({
      activate_subscription: () => SUB,
      pause_subscription: () => SUB,
      resume_subscription: () => SUB,
      terminate_subscription: () => SUB,
      cancel_subscription_termination: () => SUB,
      close_subscription: () => SUB,
      renew_subscription: () => SUB,
      clear_subscription_exception: () => SUB,
      set_subscription_payment: () => SUB,
    });

    const day = Temporal.PlainDate.from("2026-12-01");

    await subs.activate({ subscriptionId: SUB_ID, on: day }).orThrow();
    await subs.activate({ subscriptionId: SUB_ID }).orThrow();
    await subs
      .pause({ subscriptionId: SUB_ID, resumeOn: day, reason: "holiday" })
      .orThrow();
    await subs.pause({ subscriptionId: SUB_ID }).orThrow();
    await subs.resume({ subscriptionId: SUB_ID, on: day }).orThrow();
    await subs.resume({ subscriptionId: SUB_ID }).orThrow();
    await subs
      .terminate({ subscriptionId: SUB_ID, endDate: day, reason: "moved" })
      .orThrow();
    await subs.terminate({ subscriptionId: SUB_ID, endDate: day }).orThrow();
    await subs.cancelTermination(SUB_ID).orThrow();
    await subs
      .close({ subscriptionId: SUB_ID, reason: "moved", force: true })
      .orThrow();
    await subs.close({ subscriptionId: SUB_ID }).orThrow();
    await subs
      .renew({ subscriptionId: SUB_ID, endDate: day, reprice: true })
      .orThrow();
    await subs.renew({ subscriptionId: SUB_ID }).orThrow();
    await subs.clearException(SUB_ID).orThrow();
    await subs
      .setPayment({
        subscriptionId: SUB_ID,
        payment: {
          autopay: true,
          customerRef: "cus_1",
          paymentMethodRef: null,
          mandateRef: "MND-1",
        },
      })
      .orThrow();

    expect(calls.map(([fn, args]) => [fn, args])).toEqual([
      [
        "activate_subscription",
        { subscription_id: SUB_ID, on_date: "2026-12-01" },
      ],
      ["activate_subscription", { subscription_id: SUB_ID, on_date: null }],
      [
        "pause_subscription",
        { subscription_id: SUB_ID, resume_on: "2026-12-01", reason: "holiday" },
      ],
      [
        "pause_subscription",
        { subscription_id: SUB_ID, resume_on: null, reason: null },
      ],
      [
        "resume_subscription",
        { subscription_id: SUB_ID, on_date: "2026-12-01" },
      ],
      ["resume_subscription", { subscription_id: SUB_ID, on_date: null }],
      [
        "terminate_subscription",
        { subscription_id: SUB_ID, end_date: "2026-12-01", reason: "moved" },
      ],
      [
        "terminate_subscription",
        { subscription_id: SUB_ID, end_date: "2026-12-01", reason: null },
      ],
      ["cancel_subscription_termination", { subscription_id: SUB_ID }],
      [
        "close_subscription",
        { subscription_id: SUB_ID, reason: "moved", force: true },
      ],
      [
        "close_subscription",
        { subscription_id: SUB_ID, reason: null, force: false },
      ],
      [
        "renew_subscription",
        {
          subscription_id: SUB_ID,
          options: { endDate: "2026-12-01", reprice: true },
        },
      ],
      ["renew_subscription", { subscription_id: SUB_ID, options: {} }],
      ["clear_subscription_exception", { subscription_id: SUB_ID }],
      [
        "set_subscription_payment",
        {
          subscription_id: SUB_ID,
          payment: {
            autopay: true,
            customerRef: "cus_1",
            paymentMethodRef: null,
            mandateRef: "MND-1",
          },
        },
      ],
    ]);
  });

  it("schedules changes and upsells with money as text", async () => {
    const { calls, subs } = base({
      change_subscription: () => CHANGE,
      upsell_subscription: () => CHANGE,
    });

    const day = Temporal.PlainDate.from("2026-11-01");

    const changed = await subs
      .change({
        subscriptionId: SUB_ID,
        change: {
          kind: "price",
          lineId: "l1",
          unitPrice: money(2100n, "EUR"),
          effectiveOn: day,
        },
      })
      .orThrow();

    expect(changed.amount).toEqual(money(1000n, "EUR"));
    expect(changed.invoiceId).toBe(INVOICE_ID);
    expect(calls[0]?.[1]).toEqual({
      subscription_id: SUB_ID,
      change: {
        kind: "price",
        lineId: "l1",
        unitPrice: "2100",
        effectiveOn: "2026-11-01",
      },
    });

    await subs.change({
      subscriptionId: SUB_ID,
      change: { kind: "index_correction", percentBps: 300, effectiveOn: day },
    });

    expect(calls[1]?.[1]).toEqual({
      subscription_id: SUB_ID,
      change: {
        kind: "index_correction",
        percentBps: 300,
        effectiveOn: "2026-11-01",
      },
    });

    await subs.change({
      subscriptionId: SUB_ID,
      change: { kind: "price", percentBps: 300, effectiveOn: day },
    });

    const upsold = await subs
      .upsell({
        subscriptionId: SUB_ID,
        line: { description: "Seat", unitPrice: money(1000n, "EUR") },
        on: Temporal.PlainDate.from("2026-10-15"),
      })
      .orThrow();

    expect(upsold.kind).toBe("upsell");
    expect(calls[3]?.[1]).toEqual({
      subscription_id: SUB_ID,
      line: { description: "Seat", quantity: 1, unitPrice: "1000" },
      on_date: "2026-10-15",
    });

    await subs.upsell({
      subscriptionId: SUB_ID,
      line: { description: "Seat", quantity: 2, unitPrice: money(1n, "EUR") },
    });

    expect(calls[4]?.[1]["on_date"]).toBeNull();
  });

  it("reads lines, periods, events, changes and lists", async () => {
    const { calls, subs } = base({
      list_subscription_lines: () => [
        {
          id: "l1",
          subscriptionId: SUB_ID,
          kind: "addon",
          description: "Seat",
          quantity: "2",
          unitPrice: "500",
          currency: "EUR",
          startsOn: "2026-10-01",
          endsOn: "2026-12-31",
        },
        {
          id: "l2",
          subscriptionId: SUB_ID,
          kind: "plan",
          description: "Gold",
          quantity: "1",
          unitPrice: "2000",
          currency: "EUR",
          startsOn: "2026-10-01",
          endsOn: null,
        },
      ],
      list_subscription_periods: () => [PERIOD, BARE_PERIOD],
      list_subscription_events: () => [
        {
          id: "e1",
          subscriptionId: SUB_ID,
          type: "created",
          data: { a: 1 },
          actorId: "u1",
          occurredAt: AT,
        },
        {
          id: "e2",
          subscriptionId: SUB_ID,
          type: "paused",
          data: null,
          actorId: null,
          occurredAt: AT,
        },
      ],
      list_subscription_changes: () => [
        CHANGE,
        { ...CHANGE, amount: null, invoiceId: null, appliedAt: null },
      ],
      list_subscriptions: () => [SUB],
    });

    const lines = await subs.lines(SUB_ID).orThrow();

    expect(lines[0]).toMatchObject({
      kind: "addon",
      quantity: 2,
      unitPrice: money(500n, "EUR"),
    });
    expect(lines[0]?.endsOn?.toString()).toBe("2026-12-31");
    expect(lines[1]?.endsOn).toBeUndefined();

    const periods = await subs.periods(SUB_ID).orThrow();

    expect(periods[0]).toMatchObject({
      chargeStatus: "retry",
      invoiceId: INVOICE_ID,
      attempts: 1,
    });
    expect(periods[1]?.invoiceId).toBeUndefined();
    expect(periods[1]?.nextAttemptAt).toBeUndefined();

    const events = await subs.events(SUB_ID).orThrow();

    expect(events[0]?.actorId).toBe("u1");
    expect(events[1]).toMatchObject({ data: {} });
    expect(events[1]?.actorId).toBeUndefined();

    const changes = await subs.changes(SUB_ID).orThrow();

    expect(changes[1]?.amount).toBeUndefined();
    expect(changes[1]?.appliedAt).toBeUndefined();

    await subs.list({
      status: ["active", "paused"],
      planId: PLAN_ID,
      party: { type: "company", id: "c1" },
      inException: true,
      search: "gold",
      pageSize: 10,
    });

    expect(calls.at(-1)?.[1]).toEqual({
      tenant: "org-1",
      filters: {
        status: ["active", "paused"],
        planId: PLAN_ID,
        partyType: "company",
        partyId: "c1",
        inException: true,
        search: "gold",
        limit: 10,
      },
    });
    expect(await subs.list().orThrow()).toHaveLength(1);
  });

  it("reads billing results, schedules, metrics and overdue closes", async () => {
    const { calls, subs } = base({
      run_subscription_billing: () => ({
        proForma: true,
        asOf: "2026-11-01",
        invoices: [
          {
            subscriptionId: SUB_ID,
            periodId: null,
            periodStart: "2026-11-01",
            periodEnd: "2026-12-01",
            invoiceId: null,
            amount: "2000",
            currency: "EUR",
            autopay: true,
          },
          {
            subscriptionId: SUB_ID,
            periodId: PERIOD_ID,
            periodStart: "2026-11-01",
            periodEnd: "2026-12-01",
            invoiceId: INVOICE_ID,
            amount: "2000",
            currency: "EUR",
            autopay: false,
          },
        ],
        skipped: [{ subscriptionId: SUB_ID, reason: "in_exception" }],
      }),
      preview_subscription_schedule: () => [
        {
          periodNo: 1,
          periodStart: "2026-11-01",
          periodEnd: "2026-12-01",
          invoiceOn: "2026-11-01",
          amount: "2000",
          currency: "EUR",
        },
      ],
      subscription_metrics: (args) => ({
        asOf: "2026-11-01",
        currencies: [
          { currency: "EUR", mrr: "2000", arr: "24000", subscriptions: 1 },
        ],
        active: 1,
        paused: 0,
        inException: 0,
        new: 1,
        churned: 0,
        opening: args["as_of"] === null ? 0 : 4,
        retention: args["as_of"] === null ? null : 0.75,
      }),
      close_overdue_subscriptions: () => [SUB_ID],
    });

    const run = await subs
      .bill({
        asOf: Temporal.PlainDate.from("2026-11-01"),
        proForma: true,
        subscriptionId: SUB_ID,
        issue: false,
      })
      .orThrow();

    expect(run.proForma).toBe(true);
    expect(run.invoices[0]?.periodId).toBeUndefined();
    expect(run.invoices[1]?.invoiceId).toBe(INVOICE_ID);
    expect(run.skipped).toEqual([
      { subscriptionId: SUB_ID, reason: "in_exception" },
    ]);
    expect(calls[0]?.[1]).toEqual({
      tenant: "org-1",
      as_of: "2026-11-01",
      pro_forma: true,
      only_subscription: SUB_ID,
      issue: false,
    });

    await subs.bill();

    expect(calls[1]?.[1]).toEqual({
      tenant: "org-1",
      as_of: null,
      pro_forma: false,
      only_subscription: null,
      issue: null,
    });

    const schedule = await subs
      .schedule({ subscriptionId: SUB_ID, periods: 3 })
      .orThrow();

    expect(schedule[0]?.amount).toEqual(money(2000n, "EUR"));
    await subs.schedule({ subscriptionId: SUB_ID });
    expect(calls[3]?.[1]["periods"]).toBeNull();

    const none = await subs.metrics().orThrow();

    expect(none.retention).toBeUndefined();
    expect(none.currencies[0]?.arr).toEqual(money(24_000n, "EUR"));

    const some = await subs
      .metrics({ asOf: Temporal.PlainDate.from("2026-11-01") })
      .orThrow();

    expect(some.retention).toBe(0.75);
    expect(await subs.closeOverdue().orThrow()).toEqual([SUB_ID]);
    await subs.closeOverdue({ asOf: Temporal.PlainDate.from("2026-11-01") });
    expect(calls.at(-1)?.[1]["as_of"]).toBe("2026-11-01");

    const odd = base({ close_overdue_subscriptions: () => ({}) });

    expect((await odd.subs.closeOverdue()).ok).toBe(false);
  });

  it("pages and counts through the list surface", async () => {
    const { subs } = base({
      list_subscriptions: () => ({ items: [SUB], next: null, total: null }),
    });

    expect(typeof subs.subscriptionPage).toBe("function");
    expect(typeof subs.subscriptionFacets).toBe("function");
    expect(typeof subs.subscriptionCount).toBe("function");
    expect((await subs.subscriptionPage().orThrow()).items).toHaveLength(1);
  });

  it("asks for a tenant on organization-scoped calls", async () => {
    const found = router({});
    const subs = createSubscriptions({ transport: found.transport });

    expect((await subs.plans()).ok).toBe(false);
    expect((await subs.bill()).ok).toBe(false);
    expect((await subs.dueCharges()).ok).toBe(false);
    expect((await subs.metrics()).ok).toBe(false);
    expect(found.calls).toEqual([]);
  });
});

describe("createSubscriptions payments", () => {
  it("fails without a provider that takes saved methods", async () => {
    const { subs } = base({});

    expect(await subs.collect().then((r) => !r.ok && r.error.hint)).toBe(
      "SUBSCRIPTIONS_NO_PAYMENTS",
    );
    expect(
      await subs.paymentMethods("cus_1").then((r) => !r.ok && r.error.hint),
    ).toBe("SUBSCRIPTIONS_NO_PAYMENTS");
    expect(
      await subs
        .setDefaultMethod({ customer: "cus_1", paymentMethod: "pm_1" })
        .then((r) => !r.ok && r.error.hint),
    ).toBe("SUBSCRIPTIONS_NO_PAYMENTS");

    const v1: PaymentProvider = {
      apiVersion: 1,
      name: "plain",
      createPayment: () => AsyncResult.ok(payment()),
      capture: () => AsyncResult.ok(payment()),
      refund: () => AsyncResult.err(dbError("not_found", "no")),
      parseWebhook: () => AsyncResult.ok([]),
    };

    const plain = createSubscriptions({
      transport: router({}).transport,
      tenant: "org-1",
      payments: v1,
    });

    expect(
      await plain
        .createMandate({
          subscriptionId: SUB_ID,
          mandate: {
            customer: "cus_1",
            scheme: "sepa_core",
            accountHolder: "A",
            acceptance: { ipAddress: "1.1.1.1", userAgent: "x" },
          },
        })
        .then((r) => !r.ok && r.error.hint),
    ).toBe("SUBSCRIPTIONS_NO_SAVED_METHODS");
  });

  it("creates a mandate and saves it on the subscription", async () => {
    const { provider } = fakeProvider(succeeded);

    const found = router({ set_subscription_payment: () => SUB });

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: provider,
    });

    const made = await subs
      .createMandate({
        subscriptionId: SUB_ID,
        mandate: {
          customer: "cus_1",
          scheme: "sepa_core",
          iban: "DE89370400440532013000",
          accountHolder: "A",
          acceptance: { ipAddress: "1.1.1.1", userAgent: "x" },
        },
      })
      .orThrow();

    expect(made.mandate.reference).toBe("MND-1");
    expect(found.calls[0]).toEqual([
      "set_subscription_payment",
      {
        subscription_id: SUB_ID,
        payment: {
          autopay: true,
          customerRef: "cus_1",
          paymentMethodRef: "pm_1",
          mandateRef: "MND-1",
        },
      },
    ]);

    expect((await subs.paymentMethods("cus_1").orThrow())[0]?.id).toBe("pm_1");
    expect(
      (
        await subs
          .setDefaultMethod({ customer: "cus_1", paymentMethod: "pm_1" })
          .orThrow()
      ).isDefault,
    ).toBe(true);

    const refused = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: {
        ...provider,
        createMandate: () => AsyncResult.err(dbError("invalid_input", "bad")),
      },
    });

    expect(
      (
        await refused.createMandate({
          subscriptionId: SUB_ID,
          mandate: {
            customer: "cus_1",
            scheme: "sepa_core",
            accountHolder: "A",
            acceptance: { ipAddress: "1.1.1.1", userAgent: "x" },
          },
        })
      ).ok,
    ).toBe(false);

    const unsaved = createSubscriptions({
      transport: router({
        set_subscription_payment: raise("SUBSCRIPTION_STATE"),
      }).transport,
      tenant: "org-1",
      payments: provider,
    });

    const failed = await unsaved.createMandate({
      subscriptionId: SUB_ID,
      autopay: false,
      mandate: {
        customer: "cus_1",
        scheme: "sepa_core",
        accountHolder: "A",
        acceptance: { ipAddress: "1.1.1.1", userAgent: "x" },
      },
    });

    expect(!failed.ok && failed.error.hint).toBe("SUBSCRIPTION_STATE");
    expect(!failed.ok && failed.error.message).toContain(
      "the mandate was created but not saved",
    );
  });

  it("charges due periods and records each outcome", async () => {
    const charges: SavedCharge[] = [
      { payment: payment(), attempt: 1 },
      {
        payment: payment({ status: "failed", captured: money(0n, "EUR") }),
        attempt: 1,
        failure: {
          reason: "insufficient_funds",
          retryable: true,
          message: "short",
        },
        nextAttemptAt: Temporal.Instant.from("2026-10-25T10:00:00Z"),
      },
      {
        payment: payment({ status: "failed", captured: money(0n, "EUR") }),
        attempt: 3,
        failure: { reason: "account_closed", retryable: false },
      },
      { payment: payment({ status: "processing" }), attempt: 1 },
    ];

    let at = 0;

    const { provider, chargeSavedMethod } = fakeProvider(() => {
      const next = charges[at];

      at += 1;

      return next
        ? AsyncResult.ok(next)
        : AsyncResult.err(dbError("network", "timeout"));
    });

    const found = router({
      list_subscription_charges_due: () => [
        DUE,
        { ...DUE, periodId: "p2" },
        { ...DUE, periodId: "p3", attempt: 3, paymentMethodRef: null },
        { ...DUE, periodId: "p4" },
        { ...DUE, periodId: "p5" },
        { ...DUE, periodId: "p6", customerRef: null },
      ],
      record_subscription_charge: () => BARE_PERIOD,
    });

    const failures: string[] = [];

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: provider,
      onChargeFailed: (failed) => {
        failures.push(`${failed.periodId}:${failed.nextAttemptAt === null}`);
      },
    });

    const outcomes = await subs.collect({ maxRows: 10 }).orThrow();

    expect(outcomes.map((outcome) => outcome.kind)).toEqual([
      "charged",
      "failed",
      "failed",
      "pending",
      "error",
      "skipped",
    ]);
    expect(failures).toEqual(["p2:false", "p3:true"]);
    expect(chargeSavedMethod.mock.calls[0]).toEqual([
      expect.objectContaining({
        amount: money(2000n, "EUR"),
        reference: PERIOD_ID,
        customer: "cus_1",
        paymentMethod: "pm_1",
        attempt: 1,
        retry: { afterDays: [3, 5, 7] },
        metadata: {
          subscriptionId: SUB_ID,
          periodId: PERIOD_ID,
          invoiceId: INVOICE_ID,
        },
      }),
      { idempotencyKey: `subscription:${PERIOD_ID}:1` },
    ]);
    expect(chargeSavedMethod.mock.calls[2]?.[0]).not.toHaveProperty(
      "paymentMethod",
    );

    const records = found.calls.filter(
      ([fn]) => fn === "record_subscription_charge",
    );

    expect(records[0]?.[1]).toEqual({
      period_id: PERIOD_ID,
      outcome: { status: "succeeded", paymentId: "pi_1", amount: "2000" },
    });
    expect(records[1]?.[1]).toEqual({
      period_id: "p2",
      outcome: {
        status: "failed",
        failure: {
          reason: "insufficient_funds",
          retryable: true,
          message: "short",
        },
        nextAttemptAt: "2026-10-25T10:00:00Z",
      },
    });
    expect(records[2]?.[1]).toEqual({
      period_id: "p3",
      outcome: {
        status: "failed",
        failure: { reason: "account_closed", retryable: false },
      },
    });
    expect(records).toHaveLength(3);
  });

  it("derives the next try itself, and survives a throwing callback", async () => {
    const { provider } = fakeProvider(() =>
      AsyncResult.ok({
        payment: payment({ status: "failed" }),
        attempt: 1,
        failure: { reason: "card_declined", retryable: true },
      }),
    );

    const found = router({
      list_subscription_charges_due: () => [DUE],
      record_subscription_charge: () => BARE_PERIOD,
    });

    const logger = {
      error: vi.fn(),
      warn: vi.fn(),
      info: vi.fn(),
      debug: vi.fn(),
    };

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: provider,
      retry: { afterDays: [1] },
      logger,
      onChargeFailed: () => {
        throw new Error("mail down");
      },
    });

    const [outcome] = await subs.collect().orThrow();

    expect(outcome?.kind).toBe("failed");
    expect(
      outcome?.kind === "failed" && outcome.nextAttemptAt !== undefined,
    ).toBe(true);
    expect(logger.error).toHaveBeenCalledWith(
      expect.any(String),
      expect.anything(),
    );

    const quiet = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: provider,
    });

    expect((await quiet.collect().orThrow())[0]?.kind).toBe("failed");
  });

  it("reports record failures and listing failures", async () => {
    const { provider } = fakeProvider(succeeded);

    const found = router({
      list_subscription_charges_due: () => [DUE],
      record_subscription_charge: raise("SUBSCRIPTION_CHARGE_INVALID"),
    });

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: provider,
    });

    expect((await subs.collect().orThrow())[0]).toMatchObject({
      kind: "error",
      error: { hint: "SUBSCRIPTION_CHARGE_INVALID" },
    });

    const declined = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
      payments: fakeProvider(() =>
        AsyncResult.ok({
          payment: payment({ status: "failed" }),
          attempt: 1,
          failure: { reason: "other", retryable: false },
        }),
      ).provider,
    });

    expect((await declined.collect().orThrow())[0]?.kind).toBe("error");

    const broken = createSubscriptions({
      transport: router({ list_subscription_charges_due: raise("DENIED") })
        .transport,
      tenant: "org-1",
      payments: provider,
    });

    expect((await broken.collect()).ok).toBe(false);
  });

  it("lists due charges", async () => {
    const found = router({ list_subscription_charges_due: () => [DUE] });

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
    });

    const due = await subs
      .dueCharges({ asOf: Temporal.Instant.from(AT), maxRows: 5 })
      .orThrow();

    expect(due[0]).toMatchObject({
      periodId: PERIOD_ID,
      amount: money(2000n, "EUR"),
      attempt: 1,
    });
    expect(found.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      as_of: AT,
      max_rows: 5,
    });
  });

  it("applies provider events to their periods", async () => {
    const found = router({
      record_subscription_charge: (args) => {
        if (args["period_id"] === "00000000-0000-4000-8000-0000000000ff") {
          throw Object.assign(new Error("none"), {
            code: "P0002",
            hint: "SUBSCRIPTION_PERIOD_NOT_FOUND",
          });
        }

        return BARE_PERIOD;
      },
    });

    const subs = createSubscriptions({
      transport: found.transport,
      tenant: "org-1",
    });

    expect(await subs.handlePaymentEvent(event()).orThrow()).toMatchObject({
      kind: "recorded",
      event: "evt_1",
    });
    await subs.handlePaymentEvent(event({ amount: money(2000n, "EUR") }));
    await subs.handlePaymentEvent(
      event({
        type: "payment.failed",
        failure: { reason: "card_declined", retryable: true, message: "no" },
      }),
    );
    await subs.handlePaymentEvent(event({ type: "payment.failed" }));
    await subs.handlePaymentEvent(
      event({ type: "payment.reversed", reversal: { reason: "disputed" } }),
    );
    await subs.handlePaymentEvent(event({ type: "payment.reversed" }));

    expect(
      found.calls.map(
        ([, args]) => (args["outcome"] as { status: string }).status,
      ),
    ).toEqual([
      "succeeded",
      "succeeded",
      "failed",
      "failed",
      "reversed",
      "reversed",
    ]);
    expect(found.calls[1]?.[1]["outcome"]).toMatchObject({ amount: "2000" });
    expect(found.calls[4]?.[1]["outcome"]).toMatchObject({
      reason: "disputed",
    });
    expect(found.calls[5]?.[1]["outcome"]).toMatchObject({ reason: "other" });

    expect(
      await subs
        .handlePaymentEvent(event({ type: "payment.processing" }))
        .orThrow(),
    ).toMatchObject({ kind: "ignored" });
    expect(
      await subs.handlePaymentEvent(event({ reference: "order-1" })).orThrow(),
    ).toMatchObject({ kind: "ignored" });

    const { reference: _reference, ...bare } = event();

    expect(await subs.handlePaymentEvent(bare).orThrow()).toMatchObject({
      kind: "ignored",
    });
    expect(
      await subs
        .handlePaymentEvent(
          event({ reference: "00000000-0000-4000-8000-0000000000ff" }),
        )
        .orThrow(),
    ).toMatchObject({ kind: "ignored", reason: "the period is unknown" });

    const failing = createSubscriptions({
      transport: router({
        record_subscription_charge: raise("SUBSCRIPTION_CHARGE_INVALID"),
      }).transport,
      tenant: "org-1",
    });

    expect((await failing.handlePaymentEvent(event())).ok).toBe(false);
  });
});

describe("subscriptions block", () => {
  it("declares its manifest, events, schemas and binding", () => {
    expect(subscriptionsBlock.name).toBe("subscriptions");
    expect(subscriptionsEvents.types).toContain("subscription.charged");
    expect(subscriptionsBinding.module).toBe("subscriptions");
  });

  it("validates its input schemas", () => {
    const check = (
      schema: { "~standard": { validate: (value: unknown) => unknown } },
      value: unknown,
    ) => (schema["~standard"].validate(value) as { issues?: unknown[] }).issues;

    expect(
      check(subscriptionInputSchema, {
        planId: PLAN_ID,
        party: { type: "company", id: "c1" },
      }),
    ).toBeUndefined();
    expect(check(subscriptionInputSchema, { planId: "nope" })).toBeDefined();
    expect(
      check(subscriptionPlanInputSchema, {
        code: "gold",
        name: "Gold",
        price: money(2000n, "EUR"),
        intervalUnit: "month",
      }),
    ).toBeUndefined();
    expect(
      check(subscriptionPlanInputSchema, { code: "", name: "Gold" }),
    ).toBeDefined();
  });

  it("reads a party's subscriptions through the binding", async () => {
    const { subs } = base({ list_subscriptions: () => [SUB] });

    const read = await subscriptionsBinding.get(
      subs,
      { type: "company", id: "c1" },
      undefined,
    );

    expect(read.ok && read.data.length).toBe(1);
  });
});
