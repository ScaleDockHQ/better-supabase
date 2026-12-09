import { Stripe } from "stripe";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import { signStripeWebhook } from "../../src/blocks/webhooks/verify.ts";
import {
  money,
  retryAfter,
  stripeFailure,
  stripePayments,
  stripeReversal,
} from "../../src/commerce/index.ts";
import { testPaymentProvider } from "../../src/testing/index.ts";

const SECRET = "whsec_mandates";
const IBAN = "DE89370400440532013000";
const ACCEPTANCE = { ipAddress: "203.0.113.9", userAgent: "Mozilla/5.0" };

const MANDATE_INPUT = {
  customer: "cus_1",
  scheme: "sepa_core",
  iban: IBAN,
  accountHolder: "Jenny Rosen",
  acceptance: ACCEPTANCE,
} as const;

type Json = Record<string, unknown>;

/**
 * A Stripe API in memory behind `fetch`, so the real SDK builds the requests
 * and parses the errors: customers, saved methods, SetupIntents, mandates and
 * PaymentIntents as far as the adapter calls them.
 */
function fakeStripeHttp() {
  const requests: {
    method: string;
    path: string;
    body: URLSearchParams;
    key?: string;
  }[] = [];

  const replay = new Map<string, Response>();
  const intents = new Map<string, Json>();
  const mandates = new Map<string, Json>();
  let next = 0;

  const methods = new Map<string, Json>([
    [
      "pm_card",
      {
        id: "pm_card",
        type: "card",
        customer: "cus_1",
        card: { brand: "visa", last4: "4242", exp_month: 3, exp_year: 2030 },
      },
    ],
    [
      "pm_fail_funds",
      {
        id: "pm_fail_funds",
        type: "card",
        customer: "cus_1",
        card: { brand: "visa", last4: "9995", exp_month: 1, exp_year: 2031 },
      },
    ],
    [
      "pm_expired",
      {
        id: "pm_expired",
        type: "card",
        customer: "cus_1",
        card: { brand: "visa", last4: "0069", exp_month: 1, exp_year: 2020 },
      },
    ],
    [
      "pm_other_customer",
      {
        id: "pm_other_customer",
        type: "card",
        customer: "cus_2",
        card: { brand: "visa", last4: "1111", exp_month: 1, exp_year: 2031 },
      },
    ],
  ]);

  const customers = new Map<string, Json>([
    [
      "cus_1",
      { id: "cus_1", invoice_settings: { default_payment_method: null } },
    ],
  ]);

  const json = (status: number, body: unknown): Response =>
    Response.json(body, {
      status,
      headers: { "content-type": "application/json", "request-id": "req_fake" },
    });

  const missing = (what: string): Response =>
    json(404, {
      error: {
        type: "invalid_request_error",
        code: "resource_missing",
        message: `No such ${what}`,
      },
    });

  const intentFor = (form: URLSearchParams, status: string): Json => {
    next += 1;
    const metadata: Record<string, string> = {};

    for (const [key, value] of form) {
      const found = /^metadata\[(.+)\]$/.exec(key);

      if (found?.[1]) {
        metadata[found[1]] = value;
      }
    }

    const intent: Json = {
      id: `pi_${next}`,
      status,
      amount: Number(form.get("amount")),
      amount_received: status === "succeeded" ? Number(form.get("amount")) : 0,
      currency: form.get("currency"),
      capture_method: form.get("capture_method") ?? "automatic",
      client_secret: `pi_${next}_secret`,
      metadata,
      latest_charge: null,
    };

    intents.set(intent["id"] as string, intent);

    return intent;
  };

  const handle = (
    method: string,
    url: URL,
    form: URLSearchParams,
  ): Response => {
    const path = url.pathname;
    const part = path.split("/");

    if (method === "POST" && path === "/v1/setup_intents") {
      next += 1;
      const methodId = form.get("payment_method") ?? `pm_sepa_${next}`;

      methods.set(methodId, {
        id: methodId,
        type: "sepa_debit",
        customer: form.get("customer"),
        sepa_debit: {
          last4: (
            form.get("payment_method_data[sepa_debit][iban]") ?? IBAN
          ).slice(-4),
          country: "DE",
        },
      });

      const mandate = {
        id: `mandate_${next}`,
        status: "active",
        payment_method: methodId,
        customer_acceptance: {
          accepted_at: Number(
            form.get("mandate_data[customer_acceptance][accepted_at]"),
          ),
        },
        payment_method_details: {
          sepa_debit: { reference: `STRIPE-MNDT-${next}` },
        },
      };

      mandates.set(mandate.id, mandate);

      return json(200, {
        id: `seti_${next}`,
        status: "succeeded",
        customer: form.get("customer"),
        payment_method: methodId,
        mandate: mandate.id,
      });
    }

    if (method === "GET" && part[2] === "mandates" && part[3]) {
      return mandates.get(part[3])
        ? json(200, mandates.get(part[3]))
        : missing(`mandate: '${part[3]}'`);
    }

    if (method === "GET" && path === "/v1/payment_methods") {
      const data = [...methods.values()].filter(
        (entry) =>
          entry["customer"] === url.searchParams.get("customer") &&
          entry["type"] === url.searchParams.get("type"),
      );

      return json(200, { object: "list", data, has_more: false });
    }

    if (method === "GET" && part[2] === "payment_methods" && part[3]) {
      return methods.get(part[3])
        ? json(200, methods.get(part[3]))
        : missing(`payment_method: '${part[3]}'`);
    }

    if (part[2] === "customers" && part[3]) {
      const customer = customers.get(part[3]);

      if (!customer) {
        return missing(`customer: '${part[3]}'`);
      }

      if (method === "POST") {
        customer["invoice_settings"] = {
          default_payment_method: form.get(
            "invoice_settings[default_payment_method]",
          ),
        };
      }

      return json(200, customer);
    }

    if (method === "POST" && path === "/v1/payment_intents") {
      if (form.get("off_session") !== "true") {
        return json(200, intentFor(form, "requires_payment_method"));
      }

      const id = form.get("payment_method") ?? "";

      if (id === "pm_fail_funds" || id === "pm_expired") {
        const intent = intentFor(form, "requires_payment_method");
        const code = id === "pm_expired" ? "expired_card" : "card_declined";

        const declineCode =
          id === "pm_expired" ? "expired_card" : "insufficient_funds";

        const error = {
          type: "card_error",
          code,
          decline_code: declineCode,
          message: "Your card was declined.",
        };

        intent["last_payment_error"] = error;

        return json(402, { error: { ...error, payment_intent: intent } });
      }

      return json(
        200,
        intentFor(
          form,
          methods.get(id)?.["type"] === "sepa_debit"
            ? "processing"
            : "succeeded",
        ),
      );
    }

    if (part[2] === "payment_intents" && part[3]) {
      const intent = intents.get(part[3]);

      if (!intent) {
        return missing(`payment_intent: '${part[3]}'`);
      }

      if (part[4] === "cancel") {
        intent["status"] = "canceled";
      }

      return json(200, intent);
    }

    if (method === "POST" && path === "/v1/refunds") {
      return missing(`payment_intent: '${form.get("payment_intent")}'`);
    }

    return json(404, {
      error: {
        type: "invalid_request_error",
        message: `Unrecognized request URL: ${method} ${path}`,
      },
    });
  };

  const fetchFn: typeof fetch = async (input, init) => {
    const url = new URL(
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.href
          : input.url,
    );

    const method = init?.method ?? "GET";
    const headers = new Headers(init?.headers);
    const key = headers.get("idempotency-key") ?? undefined;

    const form = new URLSearchParams(
      typeof init?.body === "string" ? init.body : "",
    );

    requests.push({
      method,
      path: url.pathname,
      body: form,
      ...(key === undefined ? {} : { key }),
    });

    const cached = key === undefined ? undefined : replay.get(key);

    if (cached) {
      return cached.clone();
    }

    const response = handle(method, url, form);

    if (key !== undefined) {
      replay.set(key, response.clone());
    }

    return response;
  };

  const stripe = new Stripe("sk_test_fake", {
    httpClient: Stripe.createFetchHttpClient(fetchFn),
    maxNetworkRetries: 0,
  });

  return { stripe, requests };
}

const setup = () => {
  const http = fakeStripeHttp();

  const provider = stripePayments({
    stripe: http.stripe,
    webhookSecret: SECRET,
  });

  return { ...http, provider };
};

const delivery = async (type: string, object: Json) => {
  const body = JSON.stringify({
    id: "evt_1",
    type,
    created: 1_790_000_000,
    data: { object },
  });

  return {
    headers: { "stripe-signature": await signStripeWebhook(SECRET, body) },
    body,
  };
};

describe("stripePayments mandates, saved methods and failures (faked Stripe HTTP)", () => {
  it("passes the version 2 conformance kit", async () => {
    const { provider } = setup();

    const report = await testPaymentProvider(provider, {
      savedMethods: {
        mandate: MANDATE_INPUT,
        declined: { customer: "cus_1", paymentMethod: "pm_fail_funds" },
      },
    });

    expect(report.checks.map((check) => check.name)).toEqual(
      expect.arrayContaining([
        "creates a mandate and saves its method as the default",
        "charges a saved method once for one idempotency key",
        "reports a declined charge as a failure with a retry date",
      ]),
    );
  });

  it("creates a SEPA Core mandate with the acceptance Stripe needs", async () => {
    const { provider, requests } = setup();

    const mandate = await provider
      .createMandate({
        ...MANDATE_INPUT,
        acceptance: {
          ...ACCEPTANCE,
          acceptedAt: Temporal.Instant.from("2026-11-01T10:00:00Z"),
        },
        preNotificationDays: 3,
      })
      .orThrow();

    expect(mandate).toMatchObject({
      provider: "stripe",
      scheme: "sepa_core",
      status: "active",
      customer: "cus_1",
      sequence: "FRST",
      preNotificationDays: 3,
    });
    expect(mandate.reference).toMatch(/^STRIPE-MNDT-/);
    expect(mandate.signedOn.toString()).toBe("2026-11-01");

    const form = requests.find(
      (entry) => entry.path === "/v1/setup_intents",
    )?.body;

    expect(form?.get("usage")).toBe("off_session");
    expect(form?.get("confirm")).toBe("true");
    expect(form?.get("payment_method_types[0]")).toBe("sepa_debit");
    expect(form?.get("payment_method_data[sepa_debit][iban]")).toBe(IBAN);
    expect(form?.get("mandate_data[customer_acceptance][type]")).toBe("online");
    expect(
      form?.get("mandate_data[customer_acceptance][online][ip_address]"),
    ).toBe(ACCEPTANCE.ipAddress);
  });

  it("refuses B2B mandates and a mandate without an account", async () => {
    const { provider } = setup();

    const b2b = await provider.createMandate({
      ...MANDATE_INPUT,
      scheme: "sepa_b2b",
    });

    expect(!b2b.ok && b2b.error.kind).toBe("invalid_input");
    expect(!b2b.ok && b2b.error.hint).toBe("MANDATE_SCHEME_UNSUPPORTED");

    const { iban: _iban, ...noAccount } = MANDATE_INPUT;
    const bare = await provider.createMandate(noAccount);

    expect(!bare.ok && bare.error.hint).toBe("MANDATE_ACCOUNT_REQUIRED");
  });

  it("lists saved cards and debits and flags the default", async () => {
    const { provider } = setup();
    const mandate = await provider.createMandate(MANDATE_INPUT).orThrow();

    await provider.setDefaultMethod("cus_1", mandate.paymentMethodId).orThrow();

    const listed = await provider.listPaymentMethods("cus_1").orThrow();
    const card = listed.find((entry) => entry.id === "pm_card");
    const debit = listed.find((entry) => entry.id === mandate.paymentMethodId);

    expect(card).toMatchObject({
      type: "card",
      brand: "visa",
      last4: "4242",
      expires: "2030-03",
      isDefault: false,
    });
    expect(debit).toMatchObject({
      type: "sepa_debit",
      last4: "3000",
      brand: "DE",
      isDefault: true,
    });
  });

  it("won't default a method of another customer", async () => {
    const { provider } = setup();

    const result = await provider.setDefaultMethod(
      "cus_1",
      "pm_other_customer",
    );

    expect(!result.ok && result.error.hint).toBe(
      "PAYMENT_METHOD_CUSTOMER_MISMATCH",
    );

    const unknown = await provider.setDefaultMethod("cus_1", "pm_nope");

    expect(!unknown.ok && unknown.error.kind).toBe("not_found");
  });

  it("charges the default method off-session, once per idempotency key", async () => {
    const { provider, requests } = setup();
    const mandate = await provider.createMandate(MANDATE_INPUT).orThrow();

    await provider.setDefaultMethod("cus_1", mandate.paymentMethodId).orThrow();

    const input = {
      amount: money(4900n, "EUR"),
      reference: "inv-7",
      customer: "cus_1",
    };

    const first = await provider
      .chargeSavedMethod(input, { idempotencyKey: "k1" })
      .orThrow();

    const again = await provider
      .chargeSavedMethod(input, { idempotencyKey: "k1" })
      .orThrow();

    expect(first.payment.id).toBe(again.payment.id);
    expect(first.failure).toBeUndefined();
    expect(first.payment).toMatchObject({
      status: "processing",
      reference: "inv-7",
      amount: money(4900n, "EUR"),
    });

    const charge = requests.find(
      (entry) => entry.path === "/v1/payment_intents",
    );

    expect(charge?.body.get("off_session")).toBe("true");
    expect(charge?.body.get("confirm")).toBe("true");
    expect(charge?.body.get("payment_method")).toBe(mandate.paymentMethodId);
    expect(charge?.key).toBe("k1");
  });

  it("needs a default method when none is named", async () => {
    const { provider } = setup();

    const result = await provider.chargeSavedMethod({
      amount: money(100n, "EUR"),
      reference: "r",
      customer: "cus_1",
    });

    expect(!result.ok && result.error.hint).toBe("PAYMENT_METHOD_MISSING");
  });

  it("returns a decline as a retryable failure with the next attempt on the schedule", async () => {
    const { provider } = setup();
    const now = Temporal.Instant.from("2026-11-01T00:00:00Z");

    const charge = await provider
      .chargeSavedMethod({
        amount: money(4900n, "EUR"),
        reference: "inv-8",
        customer: "cus_1",
        paymentMethod: "pm_fail_funds",
        retry: { afterDays: [3, 5] },
        now,
      })
      .orThrow();

    expect(charge.payment).toMatchObject({
      status: "failed",
      reference: "inv-8",
    });
    expect(charge.failure).toMatchObject({
      reason: "insufficient_funds",
      code: "insufficient_funds",
      retryable: true,
    });
    expect(charge.nextAttemptAt?.toString()).toBe("2026-11-04T00:00:00Z");

    const second = await provider
      .chargeSavedMethod({
        amount: money(4900n, "EUR"),
        reference: "inv-8",
        customer: "cus_1",
        paymentMethod: "pm_fail_funds",
        retry: { afterDays: [3, 5] },
        attempt: 3,
        now,
      })
      .orThrow();

    expect(second.failure?.retryable).toBe(true);
    expect(second.nextAttemptAt).toBeUndefined();
  });

  it("does not schedule a retry for a failure the customer has to fix", async () => {
    const { provider } = setup();

    const charge = await provider
      .chargeSavedMethod({
        amount: money(4900n, "EUR"),
        reference: "inv-9",
        customer: "cus_1",
        paymentMethod: "pm_expired",
        retry: { afterDays: [3] },
      })
      .orThrow();

    expect(charge.failure).toMatchObject({
      reason: "expired_method",
      retryable: false,
    });
    expect(charge.nextAttemptAt).toBeUndefined();
  });

  it("refuses an amount it can't charge", async () => {
    const { provider } = setup();

    const result = await provider.chargeSavedMethod({
      amount: money(0n, "EUR"),
      reference: "r",
      customer: "cus_1",
      paymentMethod: "pm_card",
    });

    expect(!result.ok && result.error.kind).toBe("invalid_input");
  });

  it("reports a failed SEPA debit with the normalized reason", async () => {
    const { provider } = setup();

    const events = await provider
      .parseWebhook(
        await delivery("payment_intent.payment_failed", {
          id: "pi_9",
          currency: "eur",
          amount: 4900,
          metadata: { better_supabase_reference: "inv-9" },
          last_payment_error: {
            code: "account_closed",
            message: "Account closed",
          },
        }),
      )
      .orThrow();

    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({
      type: "payment.failed",
      reference: "inv-9",
      failure: {
        reason: "account_closed",
        code: "account_closed",
        retryable: false,
      },
    });
  });

  it("reports a reversed debit as a payment.reversed event with the reason", async () => {
    const { provider } = setup();

    const events = await provider
      .parseWebhook(
        await delivery("charge.dispute.created", {
          id: "dp_1",
          payment_intent: "pi_9",
          currency: "eur",
          amount: 4900,
          reason: "debit_not_authorized",
        }),
      )
      .orThrow();

    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({
      type: "payment.reversed",
      paymentId: "pi_9",
      amount: money(4900n, "EUR"),
      reversal: { reason: "unauthorized", code: "debit_not_authorized" },
    });
  });

  it("ignores a dispute that names no PaymentIntent", async () => {
    const { provider } = setup();

    const events = await provider
      .parseWebhook(
        await delivery("charge.dispute.created", {
          id: "dp_2",
          reason: "general",
        }),
      )
      .orThrow();

    expect(events).toEqual([]);
  });
});

describe("failure and reversal vocabulary", () => {
  it("maps Stripe codes to shared reasons", () => {
    const reason = (code: string) => stripeFailure({ code }).reason;
    const retryable = (code: string) => stripeFailure({ code }).retryable;

    expect(reason("insufficient_funds")).toBe("insufficient_funds");
    expect(reason("expired_card")).toBe("expired_method");
    expect(reason("authentication_required")).toBe("authentication_required");
    expect(reason("debit_not_authorized")).toBe("mandate_invalid");
    expect(reason("invalid_iban")).toBe("invalid_account");
    expect(reason("processing_error")).toBe("processing_error");
    expect(reason("do_not_honor")).toBe("card_declined");
    expect(retryable("do_not_honor")).toBe(true);
    expect(retryable("stolen_card")).toBe(false);
    expect(stripeFailure({}).reason).toBe("other");
  });

  it("maps dispute reasons to shared reversal reasons", () => {
    expect(stripeReversal("debit_not_authorized").reason).toBe("unauthorized");
    expect(stripeReversal("fraudulent").reason).toBe("unauthorized");
    expect(stripeReversal("insufficient_funds").reason).toBe(
      "insufficient_funds",
    );
    expect(stripeReversal("product_not_received").reason).toBe("disputed");
    expect(stripeReversal(undefined).reason).toBe("other");
  });

  it("retryAfter follows the schedule and skips hard failures", () => {
    const now = Temporal.Instant.from("2026-11-01T00:00:00Z");
    const soft = { reason: "insufficient_funds", retryable: true } as const;
    const hard = { reason: "account_closed", retryable: false } as const;

    expect(retryAfter(soft, 1, { afterDays: [2, 4] }, now)?.toString()).toBe(
      "2026-11-03T00:00:00Z",
    );
    expect(retryAfter(soft, 2, { afterDays: [2, 4] }, now)?.toString()).toBe(
      "2026-11-05T00:00:00Z",
    );
    expect(retryAfter(soft, 3, { afterDays: [2, 4] }, now)).toBeUndefined();
    expect(retryAfter(soft, 1, undefined, now)).toBeUndefined();
    expect(retryAfter(hard, 1, { afterDays: [2] }, now)).toBeUndefined();
  });
});
