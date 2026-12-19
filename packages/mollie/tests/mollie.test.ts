import { money } from "better-supabase/commerce";
import { describe, expect, it } from "vitest";

import { molliePayments } from "../src/index.ts";
import {
  cardMandate,
  failedSepa,
  mandate,
  open,
  paid,
  refund,
} from "./fixtures/payments.ts";

interface Call {
  readonly method: string;
  readonly url: string;
  readonly headers: Headers;
  readonly body: Record<string, unknown>;
}

type Route = (call: Call) => { status?: number; json: unknown } | undefined;

function setup(routes: Route[], extra: { testmode?: boolean } = {}) {
  const calls: Call[] = [];

  const fetch: typeof globalThis.fetch = (input, init) => {
    const call: Call = {
      method: init?.method ?? "GET",
      url: String(input),
      headers: new Headers(init?.headers),
      body:
        typeof init?.body === "string"
          ? (JSON.parse(init.body) as Record<string, unknown>)
          : {},
    };

    calls.push(call);

    for (const route of routes) {
      const hit = route(call);

      if (hit) {
        return Promise.resolve(
          Response.json(hit.json, { status: hit.status ?? 200 }),
        );
      }
    }

    return Promise.resolve(
      Response.json(
        { status: 404, title: "Not Found", detail: "No such thing" },
        { status: 404 },
      ),
    );
  };

  const provider = molliePayments({
    apiKey: "test_key",
    fetch,
    webhookUrl: "https://example.com/hooks/secret",
    ...extra,
  });

  return { provider, calls };
}

const on =
  (method: string, path: string, json: unknown, status = 200): Route =>
  (call) =>
    call.method === method && new URL(call.url).pathname === `/v2${path}`
      ? { status, json }
      : undefined;

describe("createPayment", () => {
  it("creates an iDEAL payment and returns the checkout url", async () => {
    const { provider, calls } = setup([on("POST", "/payments", open, 201)]);

    const result = await provider.createPayment(
      {
        amount: money(2500n, "EUR"),
        reference: "order-1",
        returnUrl: "https://example.com/return",
        metadata: { source: "web" },
        method: ["ideal", "wero"],
      },
      { idempotencyKey: "k1" },
    );

    expect(result.ok).toBe(true);

    if (!result.ok) {
      return;
    }

    expect(result.data).toMatchObject({
      id: "tr_open1",
      provider: "mollie",
      status: "requires_action",
      reference: "order-1",
      redirectUrl: "https://www.mollie.com/checkout/select-method/open1",
      metadata: { note: "x" },
    });

    const [call] = calls;

    expect(call?.headers.get("authorization")).toBe("Bearer test_key");
    expect(call?.headers.get("idempotency-key")).toBe("k1");
    expect(call?.body).toMatchObject({
      amount: { currency: "EUR", value: "25.00" },
      description: "order-1",
      redirectUrl: "https://example.com/return",
      webhookUrl: "https://example.com/hooks/secret",
      method: ["ideal", "wero"],
      sequenceType: "oneoff",
      metadata: { source: "web", better_supabase_reference: "order-1" },
    });
  });

  it("manual capture sets captureMode", async () => {
    const { provider, calls } = setup([on("POST", "/payments", open, 201)]);

    await provider.createPayment({
      amount: money(100n, "EUR"),
      reference: "r",
      returnUrl: "https://example.com/r",
      capture: "manual",
    });

    expect(calls[0]?.body["captureMode"]).toBe("manual");
  });

  it("refuses a missing return url, a zero amount and a first payment without customer", async () => {
    const { provider, calls } = setup([]);
    const amount = money(100n, "EUR");

    const noUrl = await provider.createPayment({ amount, reference: "r" });

    const zero = await provider.createPayment({
      amount: money(0n, "EUR"),
      reference: "r",
      returnUrl: "https://example.com/r",
    });

    const first = await provider.createFirstPayment({
      amount,
      reference: "r",
      returnUrl: "https://example.com/r",
    });

    expect(noUrl.ok ? "" : noUrl.error.hint).toBe(
      "PAYMENT_RETURN_URL_REQUIRED",
    );
    expect(zero.ok ? "" : zero.error.hint).toBe("PAYMENT_AMOUNT_INVALID");
    expect(first.ok ? "" : first.error.hint).toBe("PAYMENT_CUSTOMER_REQUIRED");
    expect(calls).toHaveLength(0);
  });

  it("createFirstPayment sends sequenceType first with the customer", async () => {
    const { provider, calls } = setup([on("POST", "/payments", open, 201)]);

    await provider.createFirstPayment({
      amount: money(100n, "EUR"),
      reference: "r",
      returnUrl: "https://example.com/r",
      customer: "cst_1",
      method: "ideal",
    });

    expect(calls[0]?.body).toMatchObject({
      sequenceType: "first",
      customerId: "cst_1",
      method: "ideal",
    });
  });

  it("maps Mollie problems and network failures", async () => {
    const problem = setup([
      on(
        "POST",
        "/payments",
        { status: 422, title: "Unprocessable Entity", detail: "Bad amount" },
        422,
      ),
    ]);

    const result = await problem.provider.createPayment({
      amount: money(100n, "EUR"),
      reference: "r",
      returnUrl: "https://example.com/r",
    });

    expect(result.ok ? "" : result.error.kind).toBe("invalid_input");
    expect(result.ok ? "" : result.error.message).toBe("Bad amount");

    const down = molliePayments({
      apiKey: "k",
      fetch: () => Promise.reject(new TypeError("fetch failed")),
    });

    const failed = await down.get("tr_x");

    expect(failed.ok ? "" : failed.error.kind).toBe("network");
  });

  it("testmode goes in the body of a write and the query of a read", async () => {
    const { provider, calls } = setup(
      [on("POST", "/payments", open), on("GET", "/payments/tr_open1", open)],
      { testmode: true },
    );

    await provider.createPayment({
      amount: money(100n, "EUR"),
      reference: "r",
      returnUrl: "https://example.com/r",
    });

    await provider.get("tr_open1");

    expect(calls[0]?.body["testmode"]).toBe(true);
    expect(calls[1]?.url).toContain("testmode=true");
  });
});

describe("get, cancel, capture", () => {
  it("get maps paid, captured and refunded amounts", async () => {
    const { provider } = setup([on("GET", "/payments/tr_paid1", paid)]);
    const result = await provider.get("tr_paid1");

    expect(result.ok && result.data).toMatchObject({
      status: "succeeded",
      captured: money(2500n, "EUR"),
      refunded: money(500n, "EUR"),
    });
  });

  it("get rejects an id that is not a Mollie id", async () => {
    const { provider, calls } = setup([]);
    const result = await provider.get("../customers");

    expect(result.ok).toBe(false);
    expect(calls).toHaveLength(0);
  });

  it("cancel deletes the payment", async () => {
    const { provider, calls } = setup([
      on("DELETE", "/payments/tr_open1", { ...open, status: "canceled" }),
    ]);

    const result = await provider.cancel("tr_open1");

    expect(result.ok && result.data.status).toBe("canceled");
    expect(calls[0]?.method).toBe("DELETE");
  });

  it("capture posts a capture and returns the fresh payment", async () => {
    const authorized = { ...open, status: "authorized" };

    const { provider, calls } = setup([
      on("GET", "/payments/tr_open1", { ...authorized, status: "paid" }),
      on("POST", "/payments/tr_open1/captures", { id: "cpt_1" }, 201),
    ]);

    const result = await provider.capture("tr_open1", {
      amount: money(1000n, "EUR"),
    });

    expect(result.ok && result.data.status).toBe("succeeded");

    const post = calls.find((call) => call.method === "POST");

    expect(post?.body["amount"]).toEqual({ currency: "EUR", value: "10.00" });
  });
});

describe("refund", () => {
  it("refunds what is left by default", async () => {
    const { provider, calls } = setup([
      on("GET", "/payments/tr_paid1", paid),
      on("POST", "/payments/tr_paid1/refunds", refund, 201),
    ]);

    const result = await provider.refund("tr_paid1", { reason: "Returned" });

    expect(result.ok && result.data).toMatchObject({
      id: "re_9",
      paymentId: "tr_paid1",
      status: "pending",
    });

    const post = calls.find((call) => call.method === "POST");

    expect(post?.body).toMatchObject({
      amount: { currency: "EUR", value: "20.00" },
      description: "Returned",
    });
  });

  it("refuses more than is left and another currency", async () => {
    const { provider } = setup([on("GET", "/payments/tr_paid1", paid)]);

    const over = await provider.refund("tr_paid1", {
      amount: money(2100n, "EUR"),
    });

    const other = await provider.refund("tr_paid1", {
      amount: money(100n, "USD"),
    });

    expect(over.ok ? "" : over.error.hint).toBe("REFUND_EXCEEDS_CAPTURED");
    expect(other.ok ? "" : other.error.hint).toBe("PAYMENT_CURRENCY_MISMATCH");
  });
});

describe("mandates and recurring charges", () => {
  it("createMandate posts a directdebit mandate", async () => {
    const { provider, calls } = setup([
      on("POST", "/customers/cst_1/mandates", mandate, 201),
    ]);

    const result = await provider.createMandate({
      customer: "cst_1",
      scheme: "sepa_core",
      iban: "NL55 INGB 0000 0000 00",
      accountHolder: "A. Jansen",
      acceptance: {
        ipAddress: "203.0.113.1",
        userAgent: "test",
        acceptedAt: Temporal.Instant.from("2026-12-01T10:00:00Z"),
      },
    });

    expect(result.ok && result.data).toMatchObject({
      id: "mdt_1",
      status: "active",
      reference: "MNDT-1",
      sequence: "FRST",
      preNotificationDays: 14,
    });

    expect(calls[0]?.body).toEqual({
      method: "directdebit",
      consumerName: "A. Jansen",
      consumerAccount: "NL55INGB0000000000",
      signatureDate: "2026-12-01",
    });
  });

  it("createMandate refuses B2B and a missing iban", async () => {
    const { provider } = setup([]);
    const acceptance = { ipAddress: "1.1.1.1", userAgent: "t" };

    const b2b = await provider.createMandate({
      customer: "cst_1",
      scheme: "sepa_b2b",
      iban: "NL55INGB0000000000",
      accountHolder: "A",
      acceptance,
    });

    const none = await provider.createMandate({
      customer: "cst_1",
      scheme: "sepa_core",
      accountHolder: "A",
      acceptance,
    });

    expect(b2b.ok ? "" : b2b.error.hint).toBe("MANDATE_SCHEME_UNSUPPORTED");
    expect(none.ok ? "" : none.error.hint).toBe("MANDATE_ACCOUNT_REQUIRED");
  });

  const customer = (metadata: unknown = {}) =>
    on("GET", "/customers/cst_1", { id: "cst_1", metadata });

  const mandates = on("GET", "/customers/cst_1/mandates", {
    _embedded: {
      mandates: [
        mandate,
        cardMandate,
        { ...mandate, id: "mdt_x", status: "invalid" },
      ],
    },
  });

  it("lists saved methods and flags the stored default", async () => {
    const { provider } = setup([
      mandates,
      customer({ better_supabase_default_mandate: "mdt_2" }),
    ]);

    const result = await provider.listPaymentMethods("cst_1");

    expect(result.ok && result.data).toEqual([
      {
        id: "mdt_1",
        provider: "mollie",
        customer: "cst_1",
        type: "sepa_debit",
        last4: "0000",
        brand: "NL",
        mandateId: "mdt_1",
        isDefault: false,
      },
      {
        id: "mdt_2",
        provider: "mollie",
        customer: "cst_1",
        type: "card",
        last4: "6787",
        brand: "Visa",
        expires: "2027-05",
        mandateId: "mdt_2",
        isDefault: true,
      },
    ]);
  });

  it("setDefaultMethod keeps the other customer metadata", async () => {
    const { provider, calls } = setup([
      mandates,
      on("PATCH", "/customers/cst_1", { id: "cst_1" }),
      customer({ plan: "pro" }),
    ]);

    const result = await provider.setDefaultMethod("cst_1", "mdt_1");

    expect(result.ok && result.data.isDefault).toBe(true);

    expect(calls.find((call) => call.method === "PATCH")?.body).toEqual({
      metadata: { plan: "pro", better_supabase_default_mandate: "mdt_1" },
    });

    const missing = await provider.setDefaultMethod("cst_1", "mdt_nope");

    expect(missing.ok ? "" : missing.error.hint).toBe(
      "PAYMENT_METHOD_CUSTOMER_MISMATCH",
    );
  });

  it("chargeSavedMethod posts a recurring payment on the default mandate", async () => {
    const recurring = { ...paid, id: "tr_rec1", status: "pending" };

    const { provider, calls } = setup([
      mandates,
      customer(),
      on("POST", "/payments", recurring, 201),
    ]);

    const result = await provider.chargeSavedMethod({
      amount: money(2500n, "EUR"),
      reference: "inv-1",
      customer: "cst_1",
    });

    expect(result.ok && result.data).toMatchObject({
      attempt: 1,
      payment: { id: "tr_rec1", status: "processing" },
    });

    expect(calls.find((call) => call.method === "POST")?.body).toMatchObject({
      sequenceType: "recurring",
      customerId: "cst_1",
      mandateId: "mdt_1",
      description: "inv-1",
    });
  });

  it("a failed recurring payment is a decline with the next attempt", async () => {
    const { provider } = setup([
      mandates,
      customer(),
      on("POST", "/payments", failedSepa, 201),
    ]);

    const now = Temporal.Instant.from("2026-12-10T00:00:00Z");

    const result = await provider.chargeSavedMethod({
      amount: money(2500n, "EUR"),
      reference: "inv-1",
      customer: "cst_1",
      retry: { afterDays: [3, 7] },
      now,
    });

    expect(result.ok && result.data.failure).toMatchObject({
      reason: "insufficient_funds",
      code: "AM04",
      retryable: true,
    });

    expect(result.ok && result.data.nextAttemptAt?.toString()).toBe(
      "2026-12-13T00:00:00Z",
    );
  });

  it("chargeSavedMethod without a valid mandate is not_found", async () => {
    const { provider } = setup([
      on("GET", "/customers/cst_1/mandates", { _embedded: { mandates: [] } }),
      customer(),
    ]);

    const result = await provider.chargeSavedMethod({
      amount: money(100n, "EUR"),
      reference: "r",
      customer: "cst_1",
    });

    expect(result.ok ? "" : result.error.kind).toBe("not_found");
  });
});

describe("parseWebhook", () => {
  const hook = (body: string) => ({
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body,
  });

  it("fetches the payment and maps status, refund and chargeback events", async () => {
    const { provider, calls } = setup([on("GET", "/payments/tr_paid1", paid)]);
    const result = await provider.parseWebhook(hook("id=tr_paid1"));

    expect(calls[0]?.url).toContain("embed=refunds%2Cchargebacks");

    expect(
      result.ok && result.data.map((event) => [event.id, event.type]),
    ).toEqual([
      ["tr_paid1:paid", "payment.succeeded"],
      ["re_1:refunded", "refund.succeeded"],
      ["chb_1", "payment.reversed"],
    ]);

    const events = result.ok ? result.data : [];

    expect(events[0]).toMatchObject({
      reference: "order-1",
      paymentId: "tr_paid1",
      amount: money(2500n, "EUR"),
    });

    expect(events[0]?.occurredAt.toString()).toBe("2026-12-01T10:05:00Z");
    expect(events[2]?.reversal).toMatchObject({
      reason: "refund_requested",
      code: "MD06",
    });
  });

  it("a failed payment carries the shared failure", async () => {
    const { provider } = setup([on("GET", "/payments/tr_failed1", failedSepa)]);
    const result = await provider.parseWebhook(hook("id=tr_failed1"));

    expect(result.ok && result.data[0]).toMatchObject({
      type: "payment.failed",
      failure: { reason: "insufficient_funds", retryable: true },
    });
  });

  it("works with a Request and answers an unknown id with no events", async () => {
    const { provider } = setup([]);

    const request = new Request("https://example.com/hook", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "id=tr_unknown",
    });

    const result = await provider.parseWebhook(request);

    expect(result.ok && result.data).toEqual([]);
  });

  it("refuses a body without a valid id", async () => {
    const { provider, calls } = setup([]);
    const none = await provider.parseWebhook(hook("foo=bar"));
    const bad = await provider.parseWebhook(hook("id=../x"));

    expect(none.ok).toBe(false);
    expect(bad.ok).toBe(false);
    expect(calls).toHaveLength(0);
  });

  it("refuses unsupported Connect fees and iDEAL mandate setup before dispatch", async () => {
    const { provider, calls } = setup([]);

    const payFee = await provider.createPayment({
      amount: money(1000n, "EUR"),
      reference: "order-1",
      returnUrl: "https://example.com/return",
      applicationFeeAmount: money(100n, "EUR"),
    });

    const chargeFee = await provider.chargeSavedMethod({
      amount: money(1000n, "EUR"),
      reference: "inv-1",
      customer: "cst_1",
      applicationFeeAmount: money(100n, "EUR"),
    });

    const refundFee = await provider.refund("tr_1", {
      refundApplicationFee: true,
    });

    const idealMandate = await provider.createMandate({
      customer: "cst_1",
      scheme: "sepa_core",
      accountHolder: "A",
      acceptance: { ipAddress: "1.1.1.1", userAgent: "ua" },
      setupMethod: "ideal",
      setupAmount: money(100n, "EUR"),
      returnUrl: "https://example.com/return",
    });

    expect(payFee.ok).toBe(false);
    expect(!payFee.ok && payFee.error.hint).toBe(
      "PAYMENT_APPLICATION_FEE_UNSUPPORTED",
    );
    expect(chargeFee.ok).toBe(false);
    expect(!chargeFee.ok && chargeFee.error.hint).toBe(
      "PAYMENT_APPLICATION_FEE_UNSUPPORTED",
    );
    expect(refundFee.ok).toBe(false);
    expect(!refundFee.ok && refundFee.error.hint).toBe(
      "PAYMENT_APPLICATION_FEE_UNSUPPORTED",
    );
    expect(idealMandate.ok).toBe(false);
    expect(!idealMandate.ok && idealMandate.error.hint).toBe(
      "MANDATE_SETUP_METHOD_UNSUPPORTED",
    );
    expect(calls).toHaveLength(0);
  });
});
