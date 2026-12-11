import { describe, expect, it } from "vitest";

import type {
  Payment as ProviderPayment,
  PaymentProvider,
} from "../../../src/commerce/payments.ts";

import {
  createPayments,
  paymentsBlock,
  paymentsEvents,
} from "../../../src/blocks/payments/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-11T10:00:00Z";
const PAYMENT_ID = "00000000-0000-4000-8000-0000000000a1";
const INVOICE = { type: "invoice", id: "00000000-0000-4000-8000-0000000000b1" };

const ROW = {
  id: PAYMENT_ID,
  organizationId: "org-1",
  subjectType: INVOICE.type,
  subjectId: INVOICE.id,
  accountId: null,
  accountReference: null,
  provider: "fake",
  reference: null,
  idempotencyKey: "checkout-1",
  amount: "2500",
  currency: "EUR",
  captured: "0",
  refunded: "0",
  status: "requires_action",
  captureMethod: "automatic",
  customer: null,
  failureCode: null,
  failureReason: null,
  description: null,
  metadata: {},
  settledAt: null,
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const REFUND = {
  id: "r1",
  organizationId: "org-1",
  paymentId: PAYMENT_ID,
  reference: null,
  idempotencyKey: "refund-1",
  amount: "1000",
  currency: "EUR",
  status: "pending",
  reason: null,
  settledAt: null,
  createdAt: AT,
  updatedAt: AT,
};

/** A provider that records its calls and never touches the network. */
function fakeProvider(
  name = "fake",
): PaymentProvider & { readonly calls: [string, unknown, unknown][] } {
  const calls: [string, unknown, unknown][] = [];

  const made = (status: ProviderPayment["status"]): ProviderPayment => ({
    id: "pi_1",
    provider: name,
    status,
    amount: money(2500n, "EUR"),
    captured: money(status === "succeeded" ? 2500n : 0n, "EUR"),
    refunded: money(0n, "EUR"),
    reference: PAYMENT_ID,
    clientSecret: "pi_1_secret",
    metadata: {},
  });

  return {
    apiVersion: 1,
    name,
    calls,
    createPayment: (input, options) => {
      calls.push(["createPayment", input, options]);

      return AsyncResult.ok(made("requires_action"));
    },
    capture: (id, _input, options) => {
      calls.push(["capture", id, options]);

      return AsyncResult.ok(made("succeeded"));
    },
    cancel: (id, options) => {
      calls.push(["cancel", id, options]);

      return AsyncResult.ok(made("canceled"));
    },
    refund: (id, input, options) => {
      calls.push(["refund", input, options]);

      return AsyncResult.ok({
        id: "re_1",
        paymentId: id,
        amount: money(1000n, "EUR"),
        status: "succeeded",
      });
    },
    parseWebhook: () =>
      AsyncResult.ok([
        {
          id: "evt_1",
          type: "payment.succeeded",
          paymentId: "pi_1",
          amount: money(2500n, "EUR"),
          occurredAt: Temporal.Instant.from(AT),
        },
      ]),
  };
}

describe("createPayments", () => {
  it("opens the payment, creates it at the provider with its key and mirrors the answer", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      open_payment: () => ROW,
      sync_payment: (args) => ({
        ...ROW,
        reference: args["reference"],
        status: args["status"],
      }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const paid = await payments
      .pay({
        payable: INVOICE,
        amount: money(2500n, "EUR"),
        idempotencyKey: "checkout-1",
        returnUrl: "https://example.com/done",
      })
      .orThrow();

    expect(paid.clientSecret).toBe("pi_1_secret");
    expect(paid.payment.reference).toBe("pi_1");
    expect(paid.payment.payable).toEqual(INVOICE);
    expect(transport.calls[0]).toEqual([
      "open_payment",
      expect.objectContaining({
        tenant: "org-1",
        subject_type: "invoice",
        amount: "2500",
        currency: "EUR",
        idempotency_key: "checkout-1",
        provider: "fake",
      }),
    ]);
    expect(provider.calls[0]).toEqual([
      "createPayment",
      expect.objectContaining({ reference: PAYMENT_ID }),
      { idempotencyKey: `payment:${PAYMENT_ID}` },
    ]);
    expect(transport.calls[1]?.[1]).toMatchObject({
      payment_id: PAYMENT_ID,
      reference: "pi_1",
      status: "requires_action",
      captured: "0",
    });
  });

  it("returns a settled replay without calling the provider again", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      open_payment: () => ({ ...ROW, status: "succeeded", reference: "pi_1" }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const paid = await payments
      .pay({
        payable: INVOICE,
        amount: money(2500n, "EUR"),
        idempotencyKey: "checkout-1",
      })
      .orThrow();

    expect(paid.payment.status).toBe("succeeded");
    expect(provider.calls).toEqual([]);
  });

  it("uses the account's provider for a Connect account", async () => {
    const platform = fakeProvider();
    const connected = fakeProvider();
    const seen: string[] = [];

    const transport = fieldsTransport({
      open_payment: () => ({
        ...ROW,
        accountId: "a1",
        accountReference: "acct_1",
      }),
      sync_payment: () => ROW,
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: platform,
      accountProvider: (account) => {
        seen.push(account.reference);

        return connected;
      },
    });

    await payments
      .pay({
        payable: INVOICE,
        amount: money(2500n, "EUR"),
        idempotencyKey: "k",
      })
      .orThrow();

    expect(seen).toEqual(["acct_1"]);
    expect(platform.calls).toEqual([]);
    expect(connected.calls).toHaveLength(1);
  });

  it("refunds through the provider and mirrors the refund", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      get_payment: () => ({
        ...ROW,
        status: "succeeded",
        reference: "pi_1",
        captured: "2500",
      }),
      open_payment_refund: () => REFUND,
      sync_payment_refund: (args) => ({
        ...REFUND,
        reference: args["reference"],
        status: args["status"],
      }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const refund = await payments
      .refund({ paymentId: PAYMENT_ID, amount: money(1000n, "EUR") })
      .orThrow();

    expect(refund).toMatchObject({ reference: "re_1", status: "succeeded" });
    expect(provider.calls[0]).toEqual([
      "refund",
      { amount: money(1000n, "EUR") },
      { idempotencyKey: "refund:r1" },
    ]);
  });

  it("captures and cancels through the provider", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      get_payment: () => ({ ...ROW, status: "authorized", reference: "pi_1" }),
      sync_payment: (args) => ({ ...ROW, status: args["status"] }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    expect(
      (await payments.capture({ paymentId: PAYMENT_ID }).orThrow()).status,
    ).toBe("succeeded");
    expect((await payments.cancel(PAYMENT_ID).orThrow()).status).toBe(
      "cancelled",
    );
  });

  it("refuses a payment taken by another provider", async () => {
    const transport = fieldsTransport({
      get_payment: () => ({ ...ROW, provider: "other", reference: "pi_1" }),
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: fakeProvider(),
    });

    const captured = await payments.capture({ paymentId: PAYMENT_ID });

    expect(captured.ok ? "ok" : captured.error.hint).toBe(
      "PAYMENTS_NO_PROVIDER",
    );
  });

  it("checks the amount and needs a provider to pay", async () => {
    const transport = fieldsTransport({});

    const none = createPayments({ transport, tenant: "org-1" });

    const without = await none.pay({
      payable: INVOICE,
      amount: money(1n, "EUR"),
      idempotencyKey: "k",
    });

    expect(without.ok ? "ok" : without.error.hint).toBe("PAYMENTS_NO_PROVIDER");

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: fakeProvider(),
    });

    const zero = await payments.pay({
      payable: INVOICE,
      amount: money(0n, "EUR"),
      idempotencyKey: "k",
    });

    expect(zero.ok ? "ok" : zero.error.hint).toBe("PAYMENT_AMOUNT_INVALID");
    expect(transport.calls).toEqual([]);
  });

  it("applies webhook events from the inbox and from a direct delivery", async () => {
    const transport = fieldsTransport({
      apply_payment_event: (args) => ({
        outcome: "applied",
        // SAFETY: the test passes an event object.
        eventId: (args["event"] as { id: string }).id,
        // SAFETY: as above.
        type: (args["event"] as { type: string }).type,
        paymentId: PAYMENT_ID,
      }),
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: fakeProvider(),
    });

    const handled = await payments
      .handleWebhook({
        id: "evt_d",
        type: "charge.dispute.created",
        created: 1_765_000_000,
        data: {
          object: {
            id: "dp_1",
            payment_intent: "pi_1",
            amount: 2500,
            currency: "eur",
            status: "needs_response",
            reason: "fraudulent",
          },
        },
      })
      .orThrow();

    expect(handled).toEqual([
      {
        eventId: "evt_d",
        type: "dispute.created",
        outcome: "applied",
        paymentId: PAYMENT_ID,
      },
    ]);
    expect(transport.calls[0]?.[1]).toEqual({
      provider: "fake",
      event: {
        id: "evt_d",
        type: "dispute.created",
        paymentId: "pi_1",
        amount: "2500",
        dispute: { id: "dp_1", status: "needs_response", reason: "fraudulent" },
      },
    });

    const direct = await payments
      .webhook({ headers: new Headers(), body: "{}" })
      .orThrow();

    expect(direct[0]?.type).toBe("payment.succeeded");
    expect(transport.calls[1]?.[1]).toMatchObject({
      event: { id: "evt_1", amount: "2500", paymentId: "pi_1" },
    });
  });

  it("passes a database error through", async () => {
    const transport = fieldsTransport({
      list_payment_disputes: () => {
        throw Object.assign(new Error("no"), {
          code: "42501",
          hint: "PAYMENTS_FORBIDDEN",
        });
      },
    });

    const payments = createPayments({ transport, tenant: "org-1" });
    const read = await payments.disputes();

    expect(read.ok ? "ok" : read.error.hint).toBe("PAYMENTS_FORBIDDEN");
  });

  it("declares its manifest and events", () => {
    expect(paymentsBlock.name).toBe("payments");
    expect(paymentsBlock.sql).toEqual(["payments"]);
    expect(paymentsEvents.types).toContain("payment.succeeded");
  });
});
