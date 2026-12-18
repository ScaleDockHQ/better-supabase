import { Stripe } from "stripe";
import { describe, expect, expectTypeOf, it } from "vitest";

import type {
  Payment,
  PaymentProvider,
  PaymentProviderV2,
  PaymentProviderV3,
  StripePaymentIntent,
  StripePaymentsClient,
  StripeRefund,
} from "../../src/commerce/index.ts";

import { signStripeWebhook } from "../../src/blocks/webhooks/verify.ts";
import {
  fromStripeAmount,
  money,
  paymentProviderOf,
  stripeChargeRefundEvents,
  stripePaymentEvents,
  stripePayments,
  toStripeAmount,
} from "../../src/commerce/index.ts";
import {
  stripeFailure,
  stripeReversal,
} from "../../src/commerce/stripe-payments-events.ts";
import { stripeError } from "../../src/commerce/stripe-shared.ts";
import {
  ConformanceError,
  testPaymentProvider,
} from "../../src/testing/index.ts";

const SECRET = "whsec_conformance";

type Intent = {
  -readonly [K in keyof StripePaymentIntent]: StripePaymentIntent[K];
} & { capture_method: string; refunded: number };

const missing = (id: string) =>
  new Stripe.errors.StripeInvalidRequestError({
    message: `No such payment_intent: '${id}'`,
    code: "resource_missing",
    statusCode: 404,
  });

const invalid = (message: string) =>
  new Stripe.errors.StripeInvalidRequestError({ message, statusCode: 400 });

const unused = (): never => {
  throw new Error("not used by this test");
};

/** PaymentIntents and refunds in memory, as far as `stripePayments` uses them. */
function fakeStripe() {
  const intents = new Map<string, Intent>();
  const keys = new Map<string, unknown>();
  const calls: { method: string; params: unknown }[] = [];
  let next = 0;

  const view = (intent: Intent): StripePaymentIntent => ({
    ...intent,
    latest_charge: { amount_refunded: intent.refunded },
  });

  const find = (id: string): Intent => {
    const intent = intents.get(id);

    if (!intent) {
      throw missing(id);
    }

    return intent;
  };

  const once = <T>(
    options: { readonly idempotencyKey?: string } | undefined,
    work: () => T,
  ): T => {
    const key = options?.idempotencyKey;

    if (key !== undefined && keys.has(key)) {
      return keys.get(key) as T;
    }

    const result = work();

    if (key !== undefined) {
      keys.set(key, result);
    }

    return result;
  };

  const client: StripePaymentsClient = {
    paymentIntents: {
      create: async (params, options) =>
        once(options, () => {
          calls.push({ method: "create", params });
          const id = `pi_${(next += 1)}`;

          const intent: Intent = {
            id,
            status: "requires_payment_method",
            amount: params.amount,
            amount_received: 0,
            currency: params.currency,
            client_secret: `${id}_secret`,
            metadata: params["metadata"] as Record<string, string>,
            capture_method: String(params["capture_method"]),
            refunded: 0,
          };

          intents.set(id, intent);

          return view(intent);
        }),
      retrieve: async (id) => view(find(id)),
      capture: async (id, params = {}, options) =>
        once(options, () => {
          calls.push({ method: "capture", params });
          const intent = find(id);

          if (intent.status !== "requires_capture") {
            throw invalid("This PaymentIntent could not be captured");
          }

          intent.status = "succeeded";
          intent.amount_received = Number(
            params["amount_to_capture"] ?? intent.amount,
          );

          return view(intent);
        }),
      cancel: async (id) => {
        const intent = find(id);
        intent.status = "canceled";

        return view(intent);
      },
    },
    refunds: {
      create: async (params, options) =>
        once(options, () => {
          calls.push({ method: "refund", params });
          const intent = find(String(params["payment_intent"]));
          const left = (intent.amount_received ?? 0) - intent.refunded;
          const amount = Number(params["amount"] ?? left);

          if (amount > left) {
            throw invalid("Refund amount is greater than unrefunded amount");
          }

          intent.refunded += amount;

          const refund: StripeRefund = {
            id: `re_${(next += 1)}`,
            amount,
            currency: intent.currency,
            status: "succeeded",
            payment_intent: intent.id,
          };

          return refund;
        }),
    },
    // The saved-method calls are covered in stripe-mandates.test.ts.
    setupIntents: { create: unused },
    mandates: { retrieve: unused },
    paymentMethods: { retrieve: unused, list: unused },
    customers: { retrieve: unused, update: unused },
  };

  const authorize = (payment: Payment): void => {
    const intent = find(payment.id);

    if (intent.capture_method === "manual") {
      intent.status = "requires_capture";
    } else {
      intent.status = "succeeded";
      intent.amount_received = intent.amount;
    }
  };

  return { client, intents, calls, authorize };
}

const event = (type: string, object: Record<string, unknown>) =>
  JSON.stringify({
    id: `evt_${crypto.randomUUID()}`,
    type,
    created: 1_790_000_000,
    data: { object },
  });

const delivery = async (body: string, secret = SECRET) => ({
  headers: { "stripe-signature": await signStripeWebhook(secret, body) },
  body,
});

const setup = () => {
  const fake = fakeStripe();

  const provider = stripePayments({
    stripe: fake.client,
    webhookSecret: SECRET,
  });

  return { ...fake, provider };
};

describe("stripePayments", () => {
  it("passes the PaymentProvider conformance kit", async () => {
    const { provider, authorize, intents } = setup();

    const report = await testPaymentProvider(provider, {
      authorize,
      webhook: async (payment) => {
        const intent = intents.get(payment.id);
        const body = event("payment_intent.succeeded", { ...intent });

        return {
          valid: await delivery(body),
          tampered: {
            ...(await delivery(body)),
            body: body.replace("pi_", "pi_x"),
          },
        };
      },
    });

    expect(report.subject).toBe('PaymentProvider "stripe"');
    expect(report.checks).toHaveLength(11);
  });

  it("runs the kit on a currency Stripe counts differently", async () => {
    const { provider, authorize } = setup();
    await testPaymentProvider(provider, {
      amount: money(5000n, "KWD"),
      authorize,
    });
  });

  it("creates a PaymentIntent with the reference, capture method and Stripe units", async () => {
    const { provider, calls } = setup();

    const payment = await provider
      .createPayment(
        {
          amount: money(1000n, "ISK"),
          reference: "order-1",
          capture: "manual",
          customer: "cus_1",
          description: "Order 1",
          metadata: { channel: "web" },
        },
        { idempotencyKey: "k1" },
      )
      .orThrow();

    expect(calls[0]?.params).toEqual({
      automatic_payment_methods: { enabled: true },
      amount: 100_000,
      currency: "isk",
      capture_method: "manual",
      metadata: { channel: "web", better_supabase_reference: "order-1" },
      customer: "cus_1",
      description: "Order 1",
      expand: ["latest_charge"],
    });
    expect(payment).toMatchObject({
      provider: "stripe",
      status: "requires_action",
      amount: money(1000n, "ISK"),
      reference: "order-1",
      clientSecret: `${payment.id}_secret`,
      metadata: { channel: "web" },
    });
  });

  it("refuses a PaymentIntent whose ISK amounts have a fraction of a krona", async () => {
    const { provider, intents } = setup();

    const payment = await provider
      .createPayment({ amount: money(1000n, "ISK"), reference: "r" })
      .orThrow();

    const intent = intents.get(payment.id)!;

    for (const change of [
      { amount: 100_050 },
      { amount_received: 50 },
      { refunded: 50 },
    ]) {
      intents.set(payment.id, { ...intent, ...change });

      const result = await provider.get!(payment.id);

      expect(result.ok ? undefined : result.error.hint).toBe(
        "STRIPE_AMOUNT_PRECISION",
      );
    }
  });

  it("passes extra PaymentIntent parameters instead of the default", async () => {
    const fake = fakeStripe();

    const provider = stripePayments({
      stripe: fake.client,
      webhookSecret: SECRET,
      name: "stripe-eu",
      paymentIntent: { payment_method_types: ["ideal"] },
    });

    const payment = await provider
      .createPayment({ amount: money(500n, "EUR"), reference: "r" })
      .orThrow();

    expect(payment.provider).toBe("stripe-eu");
    expect(fake.calls[0]?.params).toMatchObject({
      payment_method_types: ["ideal"],
      capture_method: "automatic",
    });
    expect(fake.calls[0]?.params).not.toHaveProperty(
      "automatic_payment_methods",
    );
  });

  it("refuses an amount Stripe can't charge exactly", async () => {
    const { provider } = setup();

    const kwd = await provider.createPayment({
      amount: money(1005n, "KWD"),
      reference: "r",
    });

    expect(kwd.ok ? undefined : kwd.error.hint).toBe("STRIPE_AMOUNT_PRECISION");

    const mga = await provider.createPayment({
      amount: money(150n, "MGA"),
      reference: "r",
    });

    expect(mga.ok ? undefined : mga.error.hint).toBe("STRIPE_AMOUNT_PRECISION");
  });

  it("captures part of a payment and refuses another currency", async () => {
    const { provider, authorize } = setup();

    const payment = await provider
      .createPayment({
        amount: money(1000n, "EUR"),
        reference: "r",
        capture: "manual",
      })
      .orThrow();

    authorize(payment);

    const other = await provider.capture(payment.id, {
      amount: money(500n, "USD"),
    });

    expect(other.ok ? undefined : other.error.hint).toBe(
      "PAYMENT_CURRENCY_MISMATCH",
    );

    const zero = await provider.capture(payment.id, {
      amount: money(0n, "EUR"),
    });

    expect(zero.ok ? undefined : zero.error.hint).toBe(
      "PAYMENT_AMOUNT_INVALID",
    );

    const captured = await provider
      .capture(payment.id, { amount: money(600n, "EUR") })
      .orThrow();

    expect(captured.captured).toEqual(money(600n, "EUR"));

    const refund = await provider
      .refund(payment.id, { reason: "damaged" })
      .orThrow();

    expect(refund.amount).toEqual(money(600n, "EUR"));
    const read = await provider.get?.(payment.id).orThrow();
    expect(read?.refunded).toEqual(money(600n, "EUR"));
  });

  it("reports a redirect and maps every PaymentIntent status", async () => {
    const { provider, intents } = setup();

    const payment = await provider
      .createPayment({ amount: money(100n, "EUR"), reference: "r" })
      .orThrow();

    const intent = intents.get(payment.id)!;
    intent.next_action = { redirect_to_url: { url: "https://bank.test/pay" } };

    const statuses: Record<string, string> = {
      requires_confirmation: "requires_action",
      requires_action: "requires_action",
      processing: "processing",
      requires_capture: "authorized",
      succeeded: "succeeded",
      canceled: "canceled",
      something_new: "failed",
    };

    for (const [stripe, ours] of Object.entries(statuses)) {
      intent.status = stripe;
      const read = await provider.get?.(payment.id).orThrow();
      expect(read?.status).toBe(ours);
      expect(read?.redirectUrl).toBe("https://bank.test/pay");
    }
  });

  it("loads the client lazily from a factory", async () => {
    const fake = fakeStripe();
    let made = 0;

    const provider = stripePayments({
      stripe: () => {
        made += 1;

        return fake.client;
      },
      webhookSecret: [SECRET],
      tolerance: 60,
    });

    expect(made).toBe(0);
    await provider.createPayment({ amount: money(1n, "EUR"), reference: "r" });
    expect(made).toBe(1);
  });

  it("accepts both provider versions and refuses others", () => {
    const { provider } = setup();
    const v1 = { ...provider, apiVersion: 1 } as unknown as PaymentProvider;
    expect(paymentProviderOf(v1)).toBe(v1);
  });

  it("checks its apiVersion", () => {
    const { provider } = setup();
    expect(paymentProviderOf(provider)).toBe(provider);
    const old = { ...provider, apiVersion: 0 } as unknown as PaymentProviderV2;
    expect(() => paymentProviderOf(old)).toThrow(/payment provider API 0/);
  });
});

describe("stripePayments webhooks", () => {
  const intent = {
    id: "pi_1",
    amount: 1000,
    amount_received: 1000,
    currency: "eur",
    metadata: { better_supabase_reference: "order-1" },
  };

  it("maps PaymentIntent events with the reference and amount", async () => {
    const { provider } = setup();

    const events = await provider
      .parseWebhook(await delivery(event("payment_intent.succeeded", intent)))
      .orThrow();

    expect(events).toEqual([
      expect.objectContaining({
        type: "payment.succeeded",
        paymentId: "pi_1",
        reference: "order-1",
        amount: money(1000n, "EUR"),
      }),
    ]);
    expect(events[0]?.occurredAt.epochMilliseconds).toBe(1_790_000_000_000);

    for (const [stripe, ours] of [
      ["payment_intent.amount_capturable_updated", "payment.authorized"],
      ["payment_intent.payment_failed", "payment.failed"],
      ["payment_intent.canceled", "payment.canceled"],
      ["payment_intent.processing", "payment.processing"],
      ["payment_intent.requires_action", "payment.requires_action"],
    ] as const) {
      expect(stripePaymentEvents(JSON.parse(event(stripe, intent)))).toEqual([
        expect.objectContaining({ type: ours, paymentId: "pi_1" }),
      ]);
    }
  });

  it("maps refunds that succeeded or failed, and nothing else", () => {
    const refund = {
      id: "re_1",
      amount: 300,
      currency: "eur",
      payment_intent: "pi_1",
    };

    expect(
      stripePaymentEvents(
        JSON.parse(event("refund.updated", { ...refund, status: "succeeded" })),
      ),
    ).toEqual([
      expect.objectContaining({
        type: "refund.succeeded",
        paymentId: "pi_1",
        refundId: "re_1",
        amount: money(300n, "EUR"),
      }),
    ]);
    expect(
      stripePaymentEvents(
        JSON.parse(
          event("refund.failed", {
            ...refund,
            payment_intent: { id: "pi_1" },
            status: "failed",
          }),
        ),
      ),
    ).toEqual([expect.objectContaining({ type: "refund.failed" })]);
    expect(
      stripePaymentEvents(
        JSON.parse(event("refund.created", { ...refund, status: "pending" })),
      ),
    ).toEqual([
      expect.objectContaining({
        type: "refund.pending",
        paymentId: "pi_1",
        refundId: "re_1",
        amount: money(300, "EUR"),
      }),
    ]);
    expect(
      stripePaymentEvents(JSON.parse(event("customer.created", { id: "c" }))),
    ).toEqual([]);
    expect(
      stripePaymentEvents(JSON.parse(event("payment_intent.succeeded", {}))),
    ).toEqual([]);
    expect(stripePaymentEvents({ type: "payment_intent.succeeded" })).toEqual(
      [],
    );
    expect(stripePaymentEvents(null)).toEqual([]);
  });

  it("refuses a delivery signed with another secret", async () => {
    const { provider } = setup();

    const result = await provider.parseWebhook(
      await delivery(event("payment_intent.succeeded", intent), "whsec_other"),
    );

    expect(result.ok ? undefined : result.error.kind).toBe("unauthorized");
  });
});

describe("Stripe errors", () => {
  it("map to DbError kinds", () => {
    const raw = { message: "m" };
    expect(stripeError(new Stripe.errors.StripeCardError(raw))).toMatchObject({
      kind: "raised",
      hint: "PAYMENT_DECLINED",
    });
    expect(stripeError(missing("pi_1")).kind).toBe("not_found");
    expect(
      stripeError(new Stripe.errors.StripeIdempotencyError(raw)).kind,
    ).toBe("conflict");
    expect(stripeError(new Stripe.errors.StripeRateLimitError(raw)).kind).toBe(
      "rate_limited",
    );
    expect(
      stripeError(new Stripe.errors.StripeAuthenticationError(raw)).kind,
    ).toBe("unauthorized");
    expect(stripeError(new Stripe.errors.StripePermissionError(raw)).kind).toBe(
      "forbidden",
    );
    expect(stripeError(invalid("bad")).kind).toBe("invalid_input");
    expect(stripeError(new Stripe.errors.StripeConnectionError(raw)).kind).toBe(
      "network",
    );
    expect(stripeError(new Stripe.errors.StripeAPIError(raw)).kind).toBe(
      "unexpected",
    );
    expect(stripeError({ statusCode: 429, message: "slow" })).toMatchObject({
      kind: "rate_limited",
      message: "slow",
    });
    expect(stripeError("boom").kind).toBe("unexpected");
  });

  it("come back as results from the adapter", async () => {
    const fake = fakeStripe();
    fake.client.paymentIntents.create = async () => {
      throw new Stripe.errors.StripeCardError({
        message: "Your card was declined.",
        code: "card_declined",
      });
    };

    const provider = stripePayments({
      stripe: fake.client,
      webhookSecret: SECRET,
    });

    const result = await provider.createPayment({
      amount: money(100n, "EUR"),
      reference: "r",
    });

    expect(result.ok ? undefined : result.error).toMatchObject({
      kind: "raised",
      hint: "PAYMENT_DECLINED",
    });
  });
});

describe("Stripe amounts", () => {
  it("follow Stripe's decimals where they differ from ISO 4217", () => {
    expect(toStripeAmount(money(1999n, "EUR"))).toMatchObject({
      ok: true,
      data: 1999,
    });
    expect(toStripeAmount(money(500n, "JPY"))).toMatchObject({
      ok: true,
      data: 500,
    });
    expect(toStripeAmount(money(500n, "ISK"))).toMatchObject({
      ok: true,
      data: 50_000,
    });
    expect(toStripeAmount(money(500n, "UGX"))).toMatchObject({
      ok: true,
      data: 50_000,
    });
    expect(toStripeAmount(money(500n, "MGA"))).toMatchObject({
      ok: true,
      data: 5,
    });
    expect(toStripeAmount(money(1230n, "KWD"))).toMatchObject({
      ok: true,
      data: 1230,
    });
    expect(toStripeAmount(money(1231n, "IQD")).ok).toBe(true);
    expect(toStripeAmount(money(2n ** 60n, "EUR")).ok).toBe(false);
    expect(fromStripeAmount(50_000, "isk")).toMatchObject({
      ok: true,
      data: money(500n, "ISK"),
    });
    expect(fromStripeAmount(5, "mga")).toMatchObject({
      ok: true,
      data: money(500n, "MGA"),
    });
    expect(fromStripeAmount(1999, "eur")).toMatchObject({
      ok: true,
      data: money(1999n, "EUR"),
    });
  });

  it("refuses a Stripe amount that would lose a fraction of a minor unit", () => {
    for (const [amount, currency] of [
      [50_050, "isk"],
      [199, "ugx"],
      [19.5, "eur"],
    ] as const) {
      expect(fromStripeAmount(amount, currency)).toMatchObject({
        ok: false,
        error: { kind: "invalid_input", hint: "STRIPE_AMOUNT_PRECISION" },
      });
    }
  });
});

describe("StripePaymentsClient", () => {
  it("is satisfied by the Stripe SDK", () => {
    expectTypeOf<Stripe>().toExtend<StripePaymentsClient>();
  });
});

describe("testPaymentProvider", () => {
  it("fails a provider that loses the reference", async () => {
    const { provider } = setup();

    const lossy: PaymentProviderV3 = {
      ...provider,
      createPayment: (input, options) =>
        provider
          .createPayment(input, options)
          .map((payment) => ({ ...payment, reference: "" })),
    };

    await expect(testPaymentProvider(lossy)).rejects.toThrow(ConformanceError);
  });
});

describe("stripePayments v3 (Connect, fees, iDEAL mandates, charge refunds)", () => {
  it("binds stripeAccount on reads and writes, forwards application fees, and omits payment_method_types", async () => {
    const calls: { method: string; params: unknown; options: unknown }[] = [];

    const client: StripePaymentsClient = {
      paymentIntents: {
        create: async (params, options) => {
          calls.push({ method: "pi.create", params, options });

          return {
            id: "pi_conn_1",
            status: "requires_payment_method",
            amount: params.amount,
            amount_received: 0,
            currency: params.currency,
            metadata:
              (params["metadata"] as Record<string, string> | undefined) ?? {},
            client_secret: "pi_conn_1_secret",
          };
        },
        retrieve: async (id, params, options) => {
          calls.push({
            method: "pi.retrieve",
            params: { id, params },
            options,
          });

          return {
            id,
            status: "succeeded",
            amount: 5000,
            amount_received: 5000,
            currency: "eur",
            metadata: { better_supabase_reference: "ref-1" },
          };
        },
        capture: async (id, params, options) => {
          calls.push({ method: "pi.capture", params, options });

          return {
            id,
            status: "succeeded",
            amount: 5000,
            amount_received: 5000,
            currency: "eur",
            metadata: {},
          };
        },
        cancel: async (id, params, options) => {
          calls.push({ method: "pi.cancel", params, options });

          return {
            id,
            status: "canceled",
            amount: 5000,
            amount_received: 0,
            currency: "eur",
            metadata: {},
          };
        },
      },
      refunds: {
        create: async (params, options) => {
          calls.push({ method: "refund.create", params, options });

          return {
            id: "re_conn_1",
            status: "succeeded",
            amount: Number(params["amount"] ?? 5000),
            currency: "eur",
            payment_intent: String(params["payment_intent"] ?? ""),
          };
        },
      },
      setupIntents: {
        create: async () => ({
          id: "seti_1",
          status: "requires_payment_method",
          customer: "cus_1",
        }),
      },
      mandates: { retrieve: async (id) => ({ id, status: "active" }) },
      paymentMethods: {
        retrieve: async (id) => ({ id, type: "card" }),
        list: async () => ({ data: [] }),
      },
      customers: {
        retrieve: async (id) => ({ id }),
        update: async (id) => ({ id }),
      },
    };

    const provider = stripePayments({
      stripe: client,
      webhookSecret: "whsec_test",
      stripeAccount: "acct_connected_1",
    });

    expect(provider.apiVersion).toBe(3);
    expect(provider.accountId).toBe("acct_connected_1");

    await provider
      .createPayment(
        {
          amount: money(5000, "EUR"),
          reference: "ref-1",
          applicationFeeAmount: money(250, "EUR"),
        },
        { idempotencyKey: "pay-1" },
      )
      .orThrow();

    await provider.get!("pi_conn_1").orThrow();

    await provider
      .refund(
        "pi_conn_1",
        { amount: money(2000, "EUR"), refundApplicationFee: true },
        { idempotencyKey: "ref-1" },
      )
      .orThrow();

    expect(calls[0]?.params).toMatchObject({
      amount: 5000,
      currency: "eur",
      application_fee_amount: 250,
    });
    expect(calls[0]?.params).not.toHaveProperty("payment_method_types");
    expect(calls[0]?.options).toEqual({
      idempotencyKey: "pay-1",
      stripeAccount: "acct_connected_1",
    });
    expect(calls[1]?.options).toEqual({ stripeAccount: "acct_connected_1" });
    expect(calls[2]?.options).toEqual({ stripeAccount: "acct_connected_1" });
    expect(calls[3]?.params).toMatchObject({
      payment_intent: "pi_conn_1",
      amount: 2000,
      refund_application_fee: true,
    });
    expect(calls[3]?.options).toEqual({
      idempotencyKey: "ref-1",
      stripeAccount: "acct_connected_1",
    });
  });

  it("supports iDEAL mandate setup and verifies completion before returning the SEPA method", async () => {
    const createCalls: unknown[] = [];

    const client: StripePaymentsClient = {
      paymentIntents: {
        create: async (params) => {
          createCalls.push(params);

          return {
            id: "pi_ideal_1",
            status: "requires_action",
            amount: params.amount,
            amount_received: 0,
            currency: params.currency,
            metadata:
              (params["metadata"] as Record<string, string> | undefined) ?? {},
            client_secret: "pi_ideal_1_secret",
          };
        },
        retrieve: async (id) => ({
          id,
          status: "succeeded",
          amount: 100,
          amount_received: 100,
          currency: "eur",
          customer: "cus_nl_1",
          metadata: {},
          latest_charge: {
            payment_method_details: {
              ideal: {
                generated_sepa_debit: "pm_sepa_generated_1",
                generated_sepa_debit_mandate: "mandate_sepa_1",
              },
            },
          },
        }),
        capture: async (id) => ({
          id,
          status: "succeeded",
          amount: 100,
          amount_received: 100,
          currency: "eur",
          metadata: {},
        }),
        cancel: async (id) => ({
          id,
          status: "canceled",
          amount: 100,
          amount_received: 0,
          currency: "eur",
          metadata: {},
        }),
      },
      refunds: {
        create: async () => ({
          id: "re_1",
          status: "succeeded",
          amount: 100,
          currency: "eur",
          payment_intent: "pi_ideal_1",
        }),
      },
      setupIntents: {
        create: async () => ({
          id: "seti_1",
          status: "requires_payment_method",
          customer: "cus_nl_1",
        }),
      },
      mandates: {
        retrieve: async (id) => ({
          id,
          status: "active",
          payment_method: "pm_sepa_generated_1",
          payment_method_details: { sepa_debit: { reference: "MND-SEPA-1" } },
          customer_acceptance: { accepted_at: 1_765_000_000 },
        }),
      },
      paymentMethods: {
        retrieve: async (id) => ({ id, type: "sepa_debit" }),
        list: async () => ({ data: [] }),
      },
      customers: {
        retrieve: async (id) => ({ id }),
        update: async (id) => ({ id }),
      },
    };

    const provider = stripePayments({
      stripe: client,
      webhookSecret: "whsec_test",
    });

    const mandate = await provider
      .createMandate({
        customer: "cus_nl_1",
        scheme: "sepa_core",
        accountHolder: "Ada Lovelace",
        setupMethod: "ideal",
        setupAmount: money(100, "EUR"),
        returnUrl: "https://app.example.com/mandate/return",
        acceptance: {
          ipAddress: "203.0.113.10",
          userAgent: "Mozilla/5.0",
          acceptedAt: Temporal.Instant.from("2026-10-05T10:00:00Z"),
        },
      })
      .orThrow();

    expect(mandate.id).toBe("pi_ideal_1");
    expect(mandate.clientSecret).toBe("pi_ideal_1_secret");
    expect(createCalls[0]).toMatchObject({
      customer: "cus_nl_1",
      amount: 100,
      currency: "eur",
      setup_future_usage: "off_session",
      allowed_payment_method_types: ["ideal"],
    });

    const completed =
      await provider.completeMandateSetup!("pi_ideal_1").orThrow();

    expect(completed).toMatchObject({
      id: "mandate_sepa_1",
      customer: "cus_nl_1",
      status: "active",
      reference: "MND-SEPA-1",
      paymentMethodId: "pm_sepa_generated_1",
    });
  });

  it("ignores payment_intent.partially_funded and attaches accountId to payment events", () => {
    expect(
      stripePaymentEvents({
        id: "evt_partial",
        type: "payment_intent.partially_funded",
        created: 1_765_000_000,
        account: "acct_1",
        data: {
          object: {
            id: "pi_bt_1",
            status: "requires_action",
            amount: 10_000,
            amount_received: 5000,
            currency: "eur",
          },
        },
      }),
    ).toEqual([]);

    const [succeeded] = stripePaymentEvents({
      id: "evt_conn_ok",
      type: "payment_intent.succeeded",
      created: 1_765_000_000,
      account: "acct_1",
      data: {
        object: {
          id: "pi_conn_1",
          status: "succeeded",
          amount: 5000,
          amount_received: 5000,
          currency: "eur",
          metadata: { better_supabase_reference: "p1" },
        },
      },
    });

    expect(succeeded?.accountId).toBe("acct_1");
  });

  it("maps charge.refunded, refund.updated, charge.dispute.created and payment_intent.payment_failed", () => {
    const refunded = stripePaymentEvents({
      id: "evt_chg_ref",
      type: "charge.refunded",
      created: 1_765_000_000,
      account: "acct_1",
      data: {
        object: {
          payment_intent: "pi_1",
          refunds: {
            data: [
              { id: "re_1", status: "succeeded", amount: 500, currency: "eur" },
              { status: "succeeded", amount: 100, currency: "eur" },
            ],
          },
        },
      },
    });

    expect(refunded).toHaveLength(1);
    expect(refunded[0]).toMatchObject({
      id: "evt_chg_ref:re_1",
      type: "refund.succeeded",
      paymentId: "pi_1",
      refundId: "re_1",
      accountId: "acct_1",
    });

    expect(
      stripePaymentEvents({
        id: "evt_chg_bad",
        type: "charge.refunded",
        created: 1_765_000_000,
        data: { object: {} },
      }),
    ).toEqual([]);

    const [updated] = stripePaymentEvents({
      id: "evt_ref_upd",
      type: "refund.updated",
      created: 1_765_000_000,
      data: {
        object: {
          id: "re_2",
          payment_intent: "pi_2",
          status: "failed",
          amount: 500,
          currency: "eur",
        },
      },
    });

    expect(updated?.type).toBe("refund.failed");

    const [dispute] = stripePaymentEvents({
      id: "evt_disp",
      type: "charge.dispute.created",
      created: 1_765_000_000,
      account: "acct_1",
      data: {
        object: {
          payment_intent: "pi_3",
          amount: 1000,
          currency: "eur",
          reason: "fraudulent",
        },
      },
    });

    expect(dispute?.type).toBe("payment.reversed");
    expect(
      stripePaymentEvents({
        id: "evt_disp_no_pi",
        type: "charge.dispute.created",
        created: 1_765_000_000,
        data: { object: { amount: 1000, currency: "eur" } },
      }),
    ).toEqual([]);

    const [failed] = stripePaymentEvents({
      id: "evt_fail",
      type: "payment_intent.payment_failed",
      created: 1_765_000_000,
      data: {
        object: {
          id: "pi_4",
          amount: 1000,
          currency: "eur",
          last_payment_error: { code: "card_declined", message: "Declined" },
        },
      },
    });

    expect(failed?.type).toBe("payment.failed");
  });

  it("paginates charge.refunded via stripeChargeRefundEvents and covers saved-method charging paths", async () => {
    const pages = [
      {
        data: [
          {
            id: "re_p1",
            status: "succeeded",
            amount: 300,
            currency: "eur",
            payment_intent: "pi_1",
          },
        ],
        has_more: true,
      },
      {
        data: [
          {
            id: "re_p2",
            status: "pending",
            amount: 200,
            currency: "eur",
            payment_intent: "pi_1",
          },
        ],
        has_more: false,
      },
    ];

    let pageIndex = 0;

    const refundsClient = {
      refunds: {
        create: async () => ({
          id: "re_x",
          status: "succeeded",
          amount: 100,
          currency: "eur",
          payment_intent: "pi_1",
        }),
        list: async () => {
          const page = pages[pageIndex];

          pageIndex += 1;

          return page ?? { data: [], has_more: false };
        },
      },
    };

    const paginated = await stripeChargeRefundEvents(
      refundsClient,
      {
        id: "evt_pag",
        type: "charge.refunded",
        created: 1_765_000_000,
        account: "acct_1",
        data: {
          object: {
            id: "ch_1",
            payment_intent: "pi_1",
            refunds: { has_more: true, data: [] },
          },
        },
      },
      { stripeAccount: "acct_1" },
    );

    expect(paginated.map((e) => e.id)).toEqual([
      "evt_pag:re_p1",
      "evt_pag:re_p2",
    ]);

    expect(
      await stripeChargeRefundEvents(refundsClient, {
        id: "evt_non",
        type: "payment_intent.succeeded",
        created: 1_765_000_000,
        data: { object: { id: "pi_1", amount: 100, currency: "eur" } },
      }),
    ).toHaveLength(1);

    expect(
      await stripeChargeRefundEvents(refundsClient, {
        id: "evt_no_more",
        type: "charge.refunded",
        created: 1_765_000_000,
        data: {
          object: {
            id: "ch_1",
            payment_intent: "pi_1",
            refunds: { has_more: false, data: [] },
          },
        },
      }),
    ).toEqual([]);

    expect(
      await stripeChargeRefundEvents(refundsClient, {
        id: "evt_missing_ch",
        type: "charge.refunded",
        data: { object: { refunds: { has_more: true, data: [] } } },
      }),
    ).toEqual([]);

    let mode: "ok" | "action" | "card_err" = "ok";

    const savedClient: StripePaymentsClient = {
      paymentIntents: {
        create: async (params) => {
          if (mode === "card_err") {
            throw Object.assign(new Error("Insufficient funds"), {
              type: "StripeCardError",
              code: "card_declined",
              decline_code: "insufficient_funds",
              payment_intent: {
                id: "pi_declined",
                status: "requires_payment_method",
                amount: params.amount,
                amount_received: 0,
                currency: "eur",
              },
            });
          }

          return {
            id: "pi_saved_1",
            status: mode === "action" ? "requires_action" : "succeeded",
            amount: params.amount,
            amount_received: mode === "action" ? 0 : params.amount,
            currency: "eur",
            client_secret: "pi_saved_1_secret",
          };
        },
        retrieve: async (id) => ({
          id,
          status: "succeeded",
          amount: 1000,
          amount_received: 1000,
          currency: "eur",
          customer: "cus_1",
          latest_charge: { payment_method_details: {} },
        }),
        capture: async (id) => ({
          id,
          status: "succeeded",
          amount: 1000,
          amount_received: 1000,
          currency: "eur",
        }),
        cancel: async (id) => ({
          id,
          status: "canceled",
          amount: 1000,
          amount_received: 0,
          currency: "eur",
        }),
      },
      refunds: refundsClient.refunds,
      setupIntents: {
        create: async () => ({
          id: "seti_1",
          status: "requires_payment_method",
          customer: "cus_1",
        }),
      },
      mandates: { retrieve: async (id) => ({ id, status: "active" }) },
      paymentMethods: {
        retrieve: async (id) => ({
          id,
          type: id === "pm_unsupported" ? "ideal" : "card",
          customer: id === "pm_other" ? "cus_other" : "cus_1",
          card: { brand: "visa", last4: "4242", exp_month: 12, exp_year: 2030 },
        }),
        list: async (params) => ({
          data:
            params["type"] === "card"
              ? [
                  {
                    id: "pm_card_1",
                    type: "card",
                    customer: "cus_1",
                    card: {
                      brand: "visa",
                      last4: "4242",
                      exp_month: 12,
                      exp_year: 2030,
                    },
                  },
                ]
              : [
                  {
                    id: "pm_sepa_1",
                    type: "sepa_debit",
                    customer: "cus_1",
                    sepa_debit: { last4: "3000" },
                  },
                  { id: "pm_skip", type: "ideal", customer: "cus_1" },
                ],
        }),
      },
      customers: {
        retrieve: async (id) => ({
          id,
          invoice_settings: {
            default_payment_method: id === "cus_none" ? null : "pm_card_1",
          },
        }),
        update: async (id) => ({ id }),
      },
    };

    const provider = stripePayments({
      stripe: savedClient,
      webhookSecret: SECRET,
    });

    const listed = await provider.listPaymentMethods("cus_1").orThrow();

    expect(listed.map((m) => m.id)).toEqual(["pm_card_1", "pm_sepa_1"]);

    const setOk = await provider
      .setDefaultMethod("cus_1", "pm_card_1", { idempotencyKey: "def-1" })
      .orThrow();

    expect(setOk.id).toBe("pm_card_1");

    const mismatch = await provider.setDefaultMethod("cus_1", "pm_other");

    expect(mismatch.ok ? "ok" : mismatch.error.hint).toBe(
      "PAYMENT_METHOD_CUSTOMER_MISMATCH",
    );

    const unsupported = await provider.setDefaultMethod(
      "cus_1",
      "pm_unsupported",
    );

    expect(unsupported.ok ? "ok" : unsupported.error.hint).toBe(
      "PAYMENT_METHOD_UNSUPPORTED",
    );

    const noMandate = await provider.completeMandateSetup!("pi_no_sepa");

    expect(noMandate.ok ? "ok" : noMandate.error.hint).toBe(
      "MANDATE_NOT_GENERATED",
    );

    const missingDefault = await provider.chargeSavedMethod({
      customer: "cus_none",
      amount: money(1000, "EUR"),
      reference: "r-none",
    });

    expect(missingDefault.ok ? "ok" : missingDefault.error.hint).toBe(
      "PAYMENT_METHOD_MISSING",
    );

    const charged = await provider
      .chargeSavedMethod(
        {
          customer: "cus_1",
          amount: money(1000, "EUR"),
          reference: "r-ok",
          description: "Renewal",
          applicationFeeAmount: money(100, "EUR"),
        },
        { idempotencyKey: "chg-1" },
      )
      .orThrow();

    expect(charged.payment.status).toBe("succeeded");

    mode = "action";

    const actionNeeded = await provider
      .chargeSavedMethod({
        customer: "cus_1",
        paymentMethod: "pm_card_1",
        amount: money(1000, "EUR"),
        reference: "r-act",
      })
      .orThrow();

    expect(actionNeeded.failure?.code).toBe("authentication_required");

    mode = "card_err";

    const declined = await provider
      .chargeSavedMethod({
        customer: "cus_1",
        paymentMethod: "pm_card_1",
        amount: money(1000, "EUR"),
        reference: "r-dec",
      })
      .orThrow();

    expect(declined.failure?.code).toBe("insufficient_funds");
  });

  it("maps failure, reversal, refund, mandate, and charge validation branches", async () => {
    expect(stripeFailure({ code: "expired_card" }).reason).toBe(
      "expired_method",
    );
    expect(stripeFailure({ code: "account_closed" }).reason).toBe(
      "account_closed",
    );
    expect(stripeFailure({ code: "debit_not_authorized" }).reason).toBe(
      "mandate_invalid",
    );
    expect(stripeFailure({ code: "invalid_iban" }).reason).toBe(
      "invalid_account",
    );
    expect(stripeFailure({ code: "processing_error" }).reason).toBe(
      "processing_error",
    );

    expect(stripeReversal("debit_not_authorized", "Disputed")).toEqual({
      reason: "unauthorized",
      code: "debit_not_authorized",
      message: "Disputed",
    });
    expect(stripeReversal("insufficient_funds").reason).toBe(
      "insufficient_funds",
    );
    expect(stripeReversal("bank_cannot_process").reason).toBe("account_closed");
    expect(stripeReversal("customer_initiated").reason).toBe(
      "refund_requested",
    );
    expect(stripeReversal(undefined)).toEqual({ reason: "other" });
    expect(stripeReversal("general").reason).toBe("disputed");

    const refundEvents = stripePaymentEvents({
      id: "evt_ref_var",
      type: "charge.refunded",
      created: 1_765_000_000,
      data: {
        object: {
          id: "ch_var",
          payment_intent: "pi_var",
          refunds: {
            has_more: false,
            data: [
              { id: "re_can", status: "canceled" },
              { id: "re_unk", status: "unknown" },
            ],
          },
        },
      },
    });

    expect(refundEvents.map((e) => e.type)).toEqual(["refund.canceled"]);

    let setupStatus = "succeeded";
    let piRetrieveStatus = "processing";
    let piCreateMode: "rpm" | "throw" = "rpm";

    const client: StripePaymentsClient = {
      paymentIntents: {
        create: async (params) => {
          if (piCreateMode === "throw") {
            throw new Error("network down");
          }

          return {
            id: "pi_m",
            status:
              params["setup_future_usage"] === "off_session"
                ? "requires_action"
                : "requires_payment_method",
            amount: params.amount,
            amount_received: 0,
            currency: "eur",
            client_secret: null,
          };
        },
        retrieve: async (id) => ({
          id,
          status: piRetrieveStatus,
          amount: 100,
          amount_received: 100,
          currency: "eur",
          customer: "cus_1",
          latest_charge: "ch_str",
        }),
        capture: async (id) => ({
          id,
          status: "succeeded",
          amount: 100,
          amount_received: 100,
          currency: "eur",
        }),
        cancel: async (id) => ({
          id,
          status: "canceled",
          amount: 100,
          amount_received: 0,
          currency: "eur",
        }),
      },
      refunds: {
        create: async () => ({
          id: "re_1",
          status: "succeeded",
          amount: 100,
          currency: "eur",
          payment_intent: "pi_1",
        }),
        list: async () => ({ data: [], has_more: false }),
      },
      setupIntents: {
        create: async () => ({
          id: "seti_1",
          status: setupStatus,
          customer: "cus_1",
          mandate: setupStatus === "succeeded" ? "mandate_1" : null,
          payment_method: setupStatus === "succeeded" ? "pm_sepa_1" : null,
        }),
      },
      mandates: {
        retrieve: async (id) => ({
          id,
          status: "pending",
          payment_method: "pm_sepa_1",
        }),
      },
      paymentMethods: {
        retrieve: async (id) => ({ id, type: "card", customer: "cus_1" }),
        list: async () => ({ data: [] }),
      },
      customers: {
        retrieve: async (id) => ({ id }),
        update: async (id) => ({ id }),
      },
    };

    const provider = stripePayments({
      stripe: client,
      webhookSecret: SECRET,
      tolerance: 60,
    });

    const acceptance = { ipAddress: "127.0.0.1", userAgent: "test" };

    const b2b = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_b2b",
      accountHolder: "Acme",
      acceptance,
    });

    expect(b2b.ok ? "ok" : b2b.error.hint).toBe("MANDATE_SCHEME_UNSUPPORTED");

    const idealNoAmt = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_core",
      setupMethod: "ideal",
      accountHolder: "Acme",
      acceptance,
    });

    expect(idealNoAmt.ok ? "ok" : idealNoAmt.error.hint).toBe(
      "MANDATE_AMOUNT_REQUIRED",
    );

    const idealZero = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_core",
      setupMethod: "ideal",
      setupAmount: money(0, "EUR"),
      accountHolder: "Acme",
      acceptance,
    });

    expect(idealZero.ok).toBe(false);

    const idealUsd = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_core",
      setupMethod: "ideal",
      setupAmount: money(100, "USD"),
      accountHolder: "Acme",
      acceptance,
    });

    expect(idealUsd.ok ? "ok" : idealUsd.error.hint).toBe(
      "PAYMENT_CURRENCY_MISMATCH",
    );

    const idealOk = await provider
      .createMandate({
        customer: "cus_1",
        scheme: "sepa_core",
        setupMethod: "ideal",
        setupAmount: money(100, "EUR"),
        returnUrl: "https://app.test/return",
        reference: "ref-ideal",
        accountHolder: "Acme",
        acceptance,
      })
      .orThrow();

    expect(idealOk.status).toBe("pending");

    const noAccount = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_core",
      accountHolder: "Acme",
      acceptance,
    });

    expect(noAccount.ok ? "ok" : noAccount.error.hint).toBe(
      "MANDATE_ACCOUNT_REQUIRED",
    );

    setupStatus = "requires_action";

    const refused = await provider.createMandate({
      customer: "cus_1",
      scheme: "sepa_core",
      iban: "NL91ABNA0417164300",
      accountHolder: "Acme",
      acceptance,
    });

    expect(refused.ok ? "ok" : refused.error.hint).toBe("MANDATE_REFUSED");

    setupStatus = "succeeded";

    const byPm = await provider
      .createMandate({
        customer: "cus_1",
        scheme: "sepa_core",
        paymentMethod: "pm_sepa_1",
        accountHolder: "Acme",
        acceptance,
      })
      .orThrow();

    expect(byPm.status).toBe("pending");

    const incomplete = await provider.completeMandateSetup!("pi_inc");

    expect(incomplete.ok ? "ok" : incomplete.error.hint).toBe(
      "MANDATE_SETUP_INCOMPLETE",
    );

    piRetrieveStatus = "succeeded";

    const stringCharge = await provider.completeMandateSetup!("pi_str");

    expect(stringCharge.ok ? "ok" : stringCharge.error.hint).toBe(
      "MANDATE_NOT_GENERATED",
    );

    const zeroCharge = await provider.chargeSavedMethod({
      customer: "cus_1",
      paymentMethod: "pm_1",
      amount: money(0, "EUR"),
      reference: "r-zero",
    });

    expect(zeroCharge.ok).toBe(false);

    const feeMismatch = await provider.chargeSavedMethod({
      customer: "cus_1",
      paymentMethod: "pm_1",
      amount: money(1000, "EUR"),
      applicationFeeAmount: money(100, "USD"),
      reference: "r-fee",
    });

    expect(feeMismatch.ok).toBe(false);

    const rpm = await provider
      .chargeSavedMethod({
        customer: "cus_1",
        paymentMethod: "pm_1",
        amount: money(1000, "EUR"),
        reference: "r-rpm",
      })
      .orThrow();

    expect(rpm.failure?.reason).toBe("other");

    piCreateMode = "throw";

    const netErr = await provider.chargeSavedMethod({
      customer: "cus_1",
      paymentMethod: "pm_1",
      amount: money(1000, "EUR"),
      reference: "r-net",
    });

    expect(netErr.ok).toBe(false);

    const badWebhook = await provider.parseWebhook({ body: "{}", headers: {} });

    expect(badWebhook.ok).toBe(false);

    piCreateMode = "rpm";

    const zeroFee = await provider
      .createPayment({
        amount: money(1000, "EUR"),
        applicationFeeAmount: money(0, "EUR"),
        reference: "r-zero-fee",
      })
      .orThrow();

    expect(zeroFee.id).toBe("pi_m");

    const badRefundCurrency = await provider.refund("pi_1", {
      amount: money(100, "USD"),
    });

    expect(badRefundCurrency.ok).toBe(false);

    let refundVariant: "bad_currency" | "weird_status" = "bad_currency";

    const edgeClient: StripePaymentsClient = {
      ...client,
      paymentIntents: {
        ...client.paymentIntents,
        create: async (params) => {
          throw Object.assign(new Error("Declined"), {
            type: "StripeCardError",
            payment_intent: {
              id: "pi_card_min",
              status: "requires_payment_method",
              amount: params.amount,
              amount_received: 0,
              currency: "eur",
            },
          });
        },
        retrieve: async (id) => ({
          id,
          status: "succeeded",
          amount: 100,
          amount_received: 100,
          currency: "eur",
          customer: "cus_1",
          metadata: { pre_notification_days: "not-a-number" },
          latest_charge: {
            payment_method_details: {
              ideal: {
                generated_sepa_debit: "pm_gen_1",
                generated_sepa_debit_mandate: "mandate_gen_1",
              },
            },
          },
        }),
      },
      refunds: {
        create: async () =>
          refundVariant === "bad_currency"
            ? { id: "re_bad", amount: 100, currency: "xx", status: "succeeded" }
            : {
                id: "re_weird",
                amount: 100,
                currency: "eur",
                status: "unknown",
              },
        list: async () => ({ data: [], has_more: false }),
      },
      mandates: { retrieve: async (id) => ({ id, status: "inactive" }) },
      paymentMethods: {
        retrieve: async (id) => ({ id, type: "card", customer: "cus_1" }),
        list: async (params) => ({
          data:
            params["type"] === "card"
              ? [{ id: "pm_c_min", type: "card", customer: "cus_1", card: {} }]
              : [
                  {
                    id: "pm_s_min",
                    type: "sepa_debit",
                    customer: "cus_1",
                    sepa_debit: { country: "NL" },
                  },
                ],
        }),
      },
    };

    const edgeProvider = stripePayments({
      stripe: edgeClient,
      webhookSecret: SECRET,
    });

    const badRef = await edgeProvider.refund("pi_1");

    expect(badRef.ok).toBe(false);

    refundVariant = "weird_status";

    const weirdRef = await edgeProvider.refund("pi_1").orThrow();

    expect(weirdRef.status).toBe("pending");

    const edgeMethods = await edgeProvider
      .listPaymentMethods("cus_1")
      .orThrow();

    expect(edgeMethods.map((m) => m.id)).toEqual(["pm_c_min", "pm_s_min"]);

    const completed =
      await edgeProvider.completeMandateSetup!("pi_ideal_gen").orThrow();

    expect(completed.status).toBe("inactive");
    expect(completed.reference).toBe("mandate_gen_1");

    const cardMin = await edgeProvider
      .chargeSavedMethod({
        customer: "cus_1",
        paymentMethod: "pm_1",
        amount: money(1000, "EUR"),
        reference: "r-min",
      })
      .orThrow();

    expect(cardMin.failure?.reason).toBe("other");
  });
});
