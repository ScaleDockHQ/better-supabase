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
import { dbError } from "../../../src/core/errors.ts";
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
  accountId?: string,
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
    apiVersion: 3,
    name,
    ...(accountId === undefined ? {} : { accountId }),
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
    createMandate: () => AsyncResult.err(dbError("invalid_input", "not used")),
    listPaymentMethods: () => AsyncResult.ok([]),
    setDefaultMethod: () =>
      AsyncResult.err(dbError("invalid_input", "not used")),
    chargeSavedMethod: () =>
      AsyncResult.err(dbError("invalid_input", "not used")),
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
    const connected = fakeProvider("fake", "acct_1");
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

const ACCOUNT = {
  id: "acc-1",
  organizationId: "org-1",
  provider: "fake",
  reference: "acct_1",
  status: "active",
  capabilities: { card_payments: "active" },
  isDefault: true,
  credentialRef: "vault:acct_1",
  createdAt: AT,
  updatedAt: AT,
};

const DISPUTE = {
  id: "d1",
  organizationId: "org-1",
  paymentId: PAYMENT_ID,
  reference: "dp_1",
  amount: "2500",
  currency: "EUR",
  status: "needs_response",
  reason: "fraudulent",
  evidenceDueAt: AT,
  closedAt: null,
  createdAt: AT,
  updatedAt: AT,
};

const METHOD = {
  id: "m1",
  organizationId: "org-1",
  payerType: "customer",
  payerId: "c1",
  provider: "fake",
  customer: "cus_1",
  reference: "pm_1",
  type: "sepa_debit",
  brand: null,
  last4: "3000",
  expires: null,
  mandateReference: "mandate_1",
  mandateStatus: "active",
  isDefault: false,
  createdAt: AT,
  updatedAt: AT,
};

describe("createPayments reads and edge paths", () => {
  it("saves and lists accounts, disputes and saved methods", async () => {
    const transport = fieldsTransport({
      save_payment_account: () => ACCOUNT,
      list_payment_accounts: () => [
        ACCOUNT,
        {
          ...ACCOUNT,
          id: "acc-2",
          isDefault: false,
          credentialRef: null,
          capabilities: null,
        },
      ],
      list_payment_disputes: () => [DISPUTE],
      list_payment_refunds: () => [REFUND],
      save_payment_method: () => METHOD,
      list_payment_methods: () => [METHOD],
      delete_payment_method: () => METHOD,
      list_payments: () => [ROW],
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: fakeProvider(),
    });

    const saved = await payments
      .saveAccount({
        provider: "fake",
        reference: "acct_1",
        status: "active",
        isDefault: true,
        credentialRef: "vault:acct_1",
      })
      .orThrow();

    expect(saved).toMatchObject({
      id: "acc-1",
      isDefault: true,
      credentialRef: "vault:acct_1",
    });
    expect(transport.calls[0]?.[1]).toMatchObject({
      status: "active",
      capabilities: null,
      is_default: true,
    });

    const accounts = await payments.accounts().orThrow();

    expect(accounts.map((a) => a.isDefault)).toEqual([true, false]);
    expect(accounts[1]?.capabilities).toEqual({});
    expect("credentialRef" in (accounts[1] ?? {})).toBe(false);

    const disputes = await payments
      .disputes({ status: "needs_response" })
      .orThrow();

    expect(disputes[0]).toMatchObject({
      reference: "dp_1",
      reason: "fraudulent",
    });
    expect(disputes[0]?.evidenceDueAt?.toString()).toBe(AT);
    expect(disputes[0]?.amount.amount).toBe(2500n);

    const refunds = await payments.refunds(PAYMENT_ID).orThrow();

    expect(refunds[0]?.status).toBe("pending");

    const method = await payments
      .saveMethod({
        payer: { type: "customer", id: "c1" },
        reference: "pm_1",
        type: "sepa_debit",
        customer: "cus_1",
        last4: "3000",
        mandateReference: "mandate_1",
        mandateStatus: "active",
      })
      .orThrow();

    expect(method).toMatchObject({
      mandateStatus: "active",
      last4: "3000",
      payer: { type: "customer", id: "c1" },
    });
    expect(
      transport.calls.find(([fn]) => fn === "save_payment_method")?.[1],
    ).toMatchObject({ provider: "fake" });

    const methods = await payments
      .methods({ payer: { type: "customer", id: "c1" } })
      .orThrow();

    expect(methods).toHaveLength(1);

    await payments.methods().orThrow();

    expect(transport.calls.at(-1)?.[1]).toMatchObject({
      payer_type: null,
      payer_id: null,
    });

    expect((await payments.deleteMethod("m1").orThrow()).id).toBe("m1");

    await payments
      .payments({ payable: INVOICE, status: "succeeded", pageSize: 5 })
      .orThrow();

    expect(transport.calls.at(-1)?.[1]).toMatchObject({
      filters: {
        subjectType: INVOICE.type,
        subjectId: INVOICE.id,
        status: "succeeded",
        limit: 5,
      },
    });

    await payments.payments().orThrow();

    expect(transport.calls.at(-1)?.[1]).toMatchObject({ filters: {} });
  });

  it("needs a provider to save a method or take a webhook without one", async () => {
    const transport = fieldsTransport({ save_payment_method: () => METHOD });
    const none = createPayments({ transport, tenant: "org-1" });

    const method = await none.saveMethod({
      payer: { type: "customer", id: "c1" },
      reference: "pm_1",
      type: "card",
    });

    expect(method.ok ? "ok" : method.error.hint).toBe("PAYMENTS_NO_PROVIDER");

    const named = await none
      .saveMethod({
        payer: { type: "customer", id: "c1" },
        reference: "pm_1",
        type: "card",
        provider: "fake",
      })
      .orThrow();

    expect(named.id).toBe("m1");

    const hook = await none.webhook({ headers: new Headers(), body: "{}" });

    expect(hook.ok ? "ok" : hook.error.hint).toBe("PAYMENTS_NO_PROVIDER");

    const captured = await createPayments({
      transport: fieldsTransport({ get_payment: () => ROW }),
      tenant: "org-1",
    }).capture({ paymentId: PAYMENT_ID });

    expect(captured.ok ? "ok" : captured.error.hint).toBe(
      "PAYMENTS_NO_PROVIDER",
    );
  });

  it("applies dispute and account events and reads every outcome", async () => {
    const outcomes = ["duplicate", "ignored", "applied"];

    const transport = fieldsTransport({
      apply_payment_event: () => ({
        outcome: outcomes.shift(),
        eventId: "evt",
        type: "x",
        paymentId: null,
      }),
    });

    const payments = createPayments({ transport, tenant: "org-1" });

    const dispute = await payments
      .applyEvent({
        kind: "dispute",
        id: "evt_d",
        type: "dispute.updated",
        paymentId: "pi_1",
        disputeId: "dp_1",
        status: "under_review",
        evidenceDueAt: Temporal.Instant.from(AT),
      })
      .orThrow();

    expect(dispute).toEqual({
      eventId: "evt",
      type: "x",
      outcome: "duplicate",
    });
    expect(transport.calls[0]?.[1]).toEqual({
      provider: "stripe",
      event: {
        id: "evt_d",
        type: "dispute.updated",
        paymentId: "pi_1",
        dispute: { id: "dp_1", status: "under_review", evidenceDueAt: AT },
      },
    });

    const account = await payments
      .applyEvent({
        kind: "account",
        id: "evt_a",
        accountId: "acct_1",
        status: "restricted",
        capabilities: { transfers: "inactive" },
      })
      .orThrow();

    expect(account.outcome).toBe("ignored");
    expect(transport.calls[1]?.[1]).toEqual({
      provider: "stripe",
      event: {
        id: "evt_a",
        type: "account.updated",
        account: {
          id: "acct_1",
          status: "restricted",
          capabilities: { transfers: "inactive" },
        },
      },
    });

    const failed = await payments
      .applyEvent({
        kind: "payment",
        event: {
          id: "evt_f",
          type: "payment.failed",
          paymentId: "pi_1",
          failure: {
            code: "do_not_honor",
            reason: "card_declined",
            retryable: false,
          },
          occurredAt: Temporal.Instant.from(AT),
        },
      })
      .orThrow();

    expect(failed.outcome).toBe("applied");
    expect(transport.calls[2]?.[1]).toMatchObject({
      event: { failureCode: "do_not_honor", failureReason: "card_declined" },
    });
  });

  it("stops at the first event the database refuses and passes a parse error through", async () => {
    const transport = fieldsTransport({
      apply_payment_event: () => {
        throw Object.assign(new Error("no"), {
          code: "42501",
          hint: "PAYMENTS_FORBIDDEN",
        });
      },
    });

    const provider = {
      ...fakeProvider(),
      parseWebhook: () =>
        AsyncResult.err(
          dbError("invalid_request", "bad signature", {
            hint: "WEBHOOK_SIGNATURE_INVALID",
          }),
        ),
    };

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const handled = await payments.handleWebhook({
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
        },
      },
    });

    expect(handled.ok ? "ok" : handled.error.hint).toBe("PAYMENTS_FORBIDDEN");

    const parsed = await payments.webhook({
      headers: new Headers(),
      body: "{}",
    });

    expect(parsed.ok ? "ok" : parsed.error.hint).toBe(
      "WEBHOOK_SIGNATURE_INVALID",
    );
  });

  it("refuses to capture a payment the provider has not made and cancels one locally", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      get_payment: () => ROW,
      sync_payment: (args) => ({
        ...ROW,
        status: args["status"],
        reference: args["reference"] === "" ? null : args["reference"],
      }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const captured = await payments.capture({
      paymentId: PAYMENT_ID,
      amount: money(100n, "EUR"),
    });

    expect(captured.ok ? "ok" : captured.error.hint).toBe(
      "PAYMENT_NOT_CAPTURABLE",
    );

    const cancelled = await payments.cancel(PAYMENT_ID).orThrow();

    expect(cancelled.status).toBe("cancelled");
    expect(provider.calls).toEqual([]);
  });

  it("refuses to cancel through a provider that can't and passes provider errors through", async () => {
    const noCancel = fakeProvider();

    Reflect.deleteProperty(noCancel, "cancel");

    const transport = fieldsTransport({
      get_payment: () => ({ ...ROW, reference: "pi_1" }),
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      provider: noCancel,
    });

    const cancelled = await payments.cancel(PAYMENT_ID);

    expect(cancelled.ok ? "ok" : cancelled.error.hint).toBe(
      "PAYMENTS_NO_PROVIDER",
    );

    const failing: PaymentProvider = {
      ...fakeProvider(),
      createPayment: () =>
        AsyncResult.err(
          dbError("invalid_request", "down", {
            hint: "PAYMENT_PROVIDER_ERROR",
          }),
        ),
      capture: () =>
        AsyncResult.err(
          dbError("invalid_request", "down", {
            hint: "PAYMENT_PROVIDER_ERROR",
          }),
        ),
      cancel: () =>
        AsyncResult.err(
          dbError("invalid_request", "down", {
            hint: "PAYMENT_PROVIDER_ERROR",
          }),
        ),
      refund: () =>
        AsyncResult.err(
          dbError("invalid_request", "down", {
            hint: "PAYMENT_PROVIDER_ERROR",
          }),
        ),
    };

    const broken = createPayments({
      transport: fieldsTransport({
        open_payment: () => ROW,
        get_payment: () => ({
          ...ROW,
          reference: "pi_1",
          status: "succeeded",
          captured: "2500",
        }),
        open_payment_refund: () => REFUND,
      }),
      tenant: "org-1",
      provider: failing,
    });

    for (const outcome of [
      await broken.pay({
        payable: INVOICE,
        amount: money(2500n, "EUR"),
        idempotencyKey: "k",
      }),
      await broken.capture({ paymentId: PAYMENT_ID }),
      await broken.cancel(PAYMENT_ID),
      await broken.refund({ paymentId: PAYMENT_ID }),
    ]) {
      expect(outcome.ok ? "ok" : outcome.error.hint).toBe(
        "PAYMENT_PROVIDER_ERROR",
      );
    }
  });

  it("checks a refund amount and keeps a refund the provider need not make", async () => {
    const provider = fakeProvider();

    const transport = fieldsTransport({
      get_payment: () => ({ ...ROW, status: "succeeded", captured: "2500" }),
      open_payment_refund: () => ({ ...REFUND, status: "succeeded" }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const zero = await payments.refund({
      paymentId: PAYMENT_ID,
      amount: money(0n, "EUR"),
    });

    expect(zero.ok ? "ok" : zero.error.hint).toBe("PAYMENT_AMOUNT_INVALID");

    const kept = await payments
      .refund({
        paymentId: PAYMENT_ID,
        amount: money(500n, "EUR"),
        reason: "duplicate",
      })
      .orThrow();

    expect(kept.status).toBe("succeeded");
    expect(transport.calls.at(-1)?.[1]).toMatchObject({
      amount: "500",
      reason: "duplicate",
      idempotency_key: null,
    });
    expect(provider.calls).toEqual([]);
  });

  it("lists payouts across statuses and applies payout, mandate and account webhook events", async () => {
    const payoutRow = (
      id: string,
      status: string,
      extra: Readonly<Record<string, unknown>> = {},
    ) => ({
      id,
      organizationId: "org-1",
      provider: "stripe",
      reference: `po_${id}`,
      amount: "12500",
      currency: "EUR",
      status,
      createdAt: "2026-10-01T10:00:00Z",
      updatedAt: "2026-10-01T10:00:00Z",
      ...extra,
    });

    const transport = fieldsTransport({
      list_payment_payouts: () => [
        payoutRow("1", "pending"),
        payoutRow("2", "in_transit", {
          accountId: "acct-1",
          arrivalDate: "2026-10-03",
        }),
        payoutRow("3", "paid"),
        payoutRow("4", "failed", {
          failureCode: "account_closed",
          failureReason: "Closed",
        }),
        payoutRow("5", "cancelled"),
        payoutRow("6", "canceled"),
      ],
      apply_payment_event: (args) => {
        const payload = args["event"] as
          | { readonly id?: string; readonly type?: string }
          | undefined;

        return {
          outcome: "applied",
          eventId: payload?.id ?? "evt",
          type: payload?.type ?? "unknown",
          result: null,
        };
      },
    });

    const payments = createPayments({ transport, tenant: "org-1" });
    const payouts = await payments.payouts({ status: "paid" }).orThrow();

    expect(payouts.map((row) => row.status)).toEqual([
      "pending",
      "in_transit",
      "paid",
      "failed",
      "cancelled",
      "cancelled",
    ]);
    expect(payouts[1]?.accountId).toBe("acct-1");
    expect(payouts[1]?.arrivalDate?.toString()).toBe("2026-10-03");
    expect(payouts[3]?.failureCode).toBe("account_closed");

    await payments
      .applyEvent({
        kind: "payout",
        id: "evt_po",
        type: "payout.failed",
        accountId: "acct_1",
        payoutId: "po_1",
        status: "failed",
        amount: money(12_500n, "EUR"),
        failureCode: "account_closed",
        failureMessage: "Closed",
      })
      .orThrow();

    await payments
      .applyEvent({
        kind: "mandate",
        id: "evt_m",
        accountId: "acct_1",
        mandateId: "mandate_1",
        reference: "MDT-1",
        status: "active",
        paymentMethodId: "pm_1",
      })
      .orThrow();

    await payments
      .applyEvent({
        kind: "account",
        id: "evt_a",
        accountId: "acct_1",
        status: "active",
        capabilities: { card_payments: "active" },
      })
      .orThrow();

    expect(
      transport.calls.filter(([fn]) => fn === "apply_payment_event"),
    ).toHaveLength(3);
  });
});
