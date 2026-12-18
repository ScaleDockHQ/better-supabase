import { describe, expect, it } from "vitest";

import {
  STRIPE_ACCOUNTS_V2_THIN_EVENTS,
  stripeAccountsV2Event,
  stripePaymentsEvents,
  verifyStripeThinWebhook,
} from "../../../src/blocks/payments/index.ts";
import { stripeClient } from "../../../src/blocks/stripe.ts";
import { signStripeWebhook } from "../../../src/blocks/webhooks/verify.ts";
import { money } from "../../../src/commerce/money.ts";

const envelope = (type: string, object: Record<string, unknown>) => ({
  id: "evt_1",
  type,
  created: 1_765_000_000,
  data: { object },
});

describe("stripePaymentsEvents", () => {
  it("reads PaymentIntent events through the shared mapping", () => {
    const [event] = stripePaymentsEvents(
      envelope("payment_intent.succeeded", {
        id: "pi_1",
        status: "succeeded",
        amount: 2500,
        amount_received: 2500,
        currency: "eur",
        metadata: { better_supabase_reference: "p1" },
      }),
    );

    expect(event).toMatchObject({
      kind: "payment",
      event: {
        type: "payment.succeeded",
        paymentId: "pi_1",
        reference: "p1",
        amount: money(2500n, "EUR"),
      },
    });
  });

  it("reads disputes with their status and evidence deadline", () => {
    const [opened] = stripePaymentsEvents(
      envelope("charge.dispute.created", {
        id: "dp_1",
        payment_intent: "pi_1",
        amount: 2500,
        currency: "eur",
        status: "warning_needs_response",
        reason: "fraudulent",
        evidence_details: { due_by: 1_766_000_000 },
      }),
    );

    expect(opened).toMatchObject({
      kind: "dispute",
      type: "dispute.created",
      disputeId: "dp_1",
      status: "needs_response",
      reason: "fraudulent",
      amount: money(2500n, "EUR"),
    });
    expect(
      opened?.kind === "dispute" ? opened.evidenceDueAt?.epochMilliseconds : 0,
    ).toBe(1_766_000_000_000);

    expect(
      stripePaymentsEvents(
        envelope("charge.dispute.closed", {
          id: "dp_1",
          payment_intent: { id: "pi_1" },
          status: "lost",
        }),
      )[0],
    ).toMatchObject({ type: "dispute.closed", status: "lost" });
    expect(
      stripePaymentsEvents(
        envelope("charge.dispute.updated", { id: "dp_1", status: "won" }),
      ),
    ).toEqual([]);
  });

  it("reads Connect account updates", () => {
    expect(
      stripePaymentsEvents(
        envelope("account.updated", {
          id: "acct_1",
          charges_enabled: true,
          capabilities: { card_payments: "active" },
        }),
      ),
    ).toEqual([
      {
        kind: "account",
        id: "evt_1",
        accountId: "acct_1",
        status: "active",
        capabilities: { card_payments: "active" },
      },
    ]);
    expect(
      stripePaymentsEvents(
        envelope("account.updated", {
          id: "acct_1",
          requirements: { disabled_reason: "requirements.past_due" },
        }),
      )[0],
    ).toMatchObject({ status: "restricted" });
    expect(
      stripePaymentsEvents(envelope("account.updated", { id: "acct_1" }))[0],
    ).toMatchObject({ status: "pending" });
  });

  it("gives nothing for other or malformed events", () => {
    expect(stripePaymentsEvents(envelope("customer.created", {}))).toEqual([]);
    expect(stripePaymentsEvents(null)).toEqual([]);
    expect(stripePaymentsEvents(envelope("account.updated", {}))).toEqual([]);
  });

  it("maps mandate.updated and all five payout.* events with accountId", () => {
    const [mandate] = stripePaymentsEvents({
      ...envelope("mandate.updated", {
        id: "mandate_1",
        payment_method: "pm_sepa_1",
        status: "active",
      }),
      account: "acct_1",
    });

    expect(mandate).toEqual({
      kind: "mandate",
      id: "evt_1",
      accountId: "acct_1",
      mandateId: "mandate_1",
      reference: "mandate_1",
      paymentMethodId: "pm_sepa_1",
      status: "active",
    });

    for (const suffix of [
      "created",
      "updated",
      "paid",
      "failed",
      "canceled",
    ] as const) {
      const [payout] = stripePaymentsEvents({
        ...envelope(`payout.${suffix}`, {
          id: "po_1",
          amount: 12_500,
          currency: "eur",
          status: suffix === "created" ? "pending" : suffix,
          arrival_date: 1_766_000_000,
          failure_code: suffix === "failed" ? "account_closed" : null,
          failure_message: suffix === "failed" ? "Bank account closed" : null,
        }),
        account: "acct_1",
      });

      expect(payout).toMatchObject({
        kind: "payout",
        id: "evt_1",
        type: `payout.${suffix}`,
        accountId: "acct_1",
        payoutId: "po_1",
        amount: money(12_500n, "EUR"),
      });
    }
  });
});

describe("Stripe Accounts v2 thin webhooks and stripeClient", () => {
  it("verifies thin webhooks with a separate secret and retrieves v2 accounts without v1 flags", async () => {
    const secret = "whsec_thin_secret";

    const body = JSON.stringify({
      id: "evt_thin_1",
      type: STRIPE_ACCOUNTS_V2_THIN_EVENTS[0],
      related_object: { id: "acct_v2_1", type: "v2.core.account" },
    });

    const header = await signStripeWebhook(secret, body);

    const verified = await verifyStripeThinWebhook(
      { body, headers: { "stripe-signature": header } },
      secret,
    );

    expect(verified.ok).toBe(true);

    if (!verified.ok) {
      return;
    }

    const wrong = await verifyStripeThinWebhook(
      { body, headers: { "stripe-signature": header } },
      "whsec_snapshot_secret",
    );

    expect(wrong.ok).toBe(false);

    const retrieves: { id: string; include?: readonly string[] }[] = [];

    const mapped = await stripeAccountsV2Event(
      {
        v2: {
          core: {
            accounts: {
              retrieve: async (id, params) => {
                retrieves.push({
                  id,
                  ...(params?.include ? { include: params.include } : {}),
                });

                return {
                  id,
                  configuration: {
                    merchant: {
                      capabilities: {
                        card_payments: { status: "active" },
                        sepa_debit_payments: { status: "pending" },
                      },
                    },
                  },
                  requirements: {
                    summary: { minimum_deadline: { status: "currently_due" } },
                  },
                };
              },
            },
          },
        },
      },
      verified.data,
    );

    expect(retrieves).toEqual([
      {
        id: "acct_v2_1",
        include: [
          "configuration.merchant",
          "configuration.customer",
          "requirements",
        ],
      },
    ]);
    expect(mapped).toMatchObject({
      kind: "account",
      id: "evt_thin_1",
      accountId: "acct_v2_1",
      status: "active",
    });
  });

  it("sets appInfo and preserves SDK default, explicit apiVersions and injected clients", async () => {
    const defaultClient = await stripeClient({ secretKey: "sk_test_default" });

    const pinEndive11 = await stripeClient({
      secretKey: "sk_test_pin11",
      apiVersion: "2026-11-18.endive",
    });

    const pinEndive12 = await stripeClient({
      secretKey: "sk_test_pin12",
      apiVersion: "2026-12-16.endive",
    });

    const injected = { custom: true } as unknown as Parameters<
      typeof stripeClient
    >[0];

    const passthrough = await stripeClient(injected);

    expect(passthrough).toBe(injected);
    expect(
      (
        defaultClient as { getAppInfoAsString?: () => string }
      ).getAppInfoAsString?.(),
    ).toContain("better-supabase/");
    expect(
      (pinEndive11 as { getApiField?: (k: string) => unknown }).getApiField?.(
        "version",
      ),
    ).toBe("2026-11-18.endive");
    expect(
      (pinEndive12 as { getApiField?: (k: string) => unknown }).getApiField?.(
        "version",
      ),
    ).toBe("2026-12-16.endive");
  });

  it("handles thin webhook validation errors, non-account events and Accounts v2 status variants", async () => {
    const secret = "whsec_thin_variants";

    const missingBody = JSON.stringify({ id: "evt_only_id" });
    const missingSig = await signStripeWebhook(secret, missingBody);

    const missing = await verifyStripeThinWebhook(
      { body: missingBody, headers: { "stripe-signature": missingSig } },
      secret,
    );

    expect(missing.ok ? "ok" : missing.error.hint).toBe(
      "PAYMENT_WEBHOOK_PAYLOAD_INVALID",
    );

    const bareBody = JSON.stringify({ id: "evt_bare", type: "v2.other.event" });
    const bareSig = await signStripeWebhook(secret, bareBody);

    const bare = await verifyStripeThinWebhook(
      { body: bareBody, headers: { "stripe-signature": bareSig } },
      secret,
    );

    expect(bare.ok ? bare.data.related_object : "err").toBeUndefined();

    const mockClient = (payload: Readonly<Record<string, unknown>>) => ({
      v2: { core: { accounts: { retrieve: async () => payload } } },
    });

    expect(
      await stripeAccountsV2Event(mockClient({}), {
        id: "evt_other",
        type: "v2.billing.meter_event",
      }),
    ).toBeUndefined();

    const reqEvent = STRIPE_ACCOUNTS_V2_THIN_EVENTS[0] ?? "";
    const capEvent = STRIPE_ACCOUNTS_V2_THIN_EVENTS[1] ?? "";

    expect(
      await stripeAccountsV2Event(mockClient({}), {
        id: "evt_no_rel",
        type: reqEvent,
      }),
    ).toBeUndefined();

    const pending = await stripeAccountsV2Event(
      mockClient({
        id: "acct_p",
        configuration: {
          merchant: { capabilities: { card_payments: { status: "pending" } } },
        },
      }),
      { id: "evt_pending", type: reqEvent, related_object: { id: "acct_p" } },
    );

    expect(pending?.kind === "account" && pending.status).toBe("pending");

    const restricted = await stripeAccountsV2Event(
      mockClient({
        id: "acct_r",
        configuration: {
          merchant: { capabilities: { card_payments: { status: "inactive" } } },
        },
      }),
      {
        id: "evt_restricted",
        type: capEvent,
        related_object: { id: "acct_r" },
      },
    );

    expect(restricted?.kind === "account" && restricted.status).toBe(
      "restricted",
    );

    const pastDue = await stripeAccountsV2Event(
      mockClient({
        id: "acct_d",
        requirements: { summary: { minimum_deadline: { status: "past_due" } } },
      }),
      { id: "evt_due", type: capEvent, related_object: { id: "acct_d" } },
    );

    expect(pastDue?.kind === "account" && pastDue.status).toBe("restricted");

    const fallback = await stripeAccountsV2Event(mockClient({ id: "acct_f" }), {
      id: "evt_fb",
      type: reqEvent,
      related_object: { id: "acct_f" },
    });

    expect(fallback?.kind === "account" && fallback.status).toBe("pending");

    expect(
      stripePaymentsEvents(envelope("payout.created", { id: "po_bad" })),
    ).toEqual([]);
    expect(
      stripePaymentsEvents(
        envelope("payout.paid", {
          id: "po_bad_amt",
          amount: 1.5,
          currency: "eur",
        }),
      ),
    ).toEqual([]);
    expect(
      stripePaymentsEvents(envelope("mandate.updated", { id: "mandate_only" })),
    ).toEqual([]);

    const disputeFallback = stripePaymentsEvents({
      id: "evt_disp_fb",
      type: "charge.dispute.updated",
      data: {
        object: {
          id: "dp_fb",
          payment_intent: "pi_fb",
          status: "unknown_status",
        },
      },
    });

    expect(disputeFallback).toEqual([
      {
        kind: "dispute",
        id: "evt_disp_fb",
        type: "dispute.updated",
        paymentId: "pi_fb",
        disputeId: "dp_fb",
        status: "needs_response",
      },
    ]);

    const payoutFallback = stripePaymentsEvents({
      id: "evt_po_fb",
      type: "payout.updated",
      data: {
        object: {
          id: "po_fb",
          amount: 500,
          currency: "eur",
          status: "unknown_status",
        },
      },
    });

    expect(payoutFallback[0]).toMatchObject({
      kind: "payout",
      type: "payout.updated",
      status: "pending",
      payoutId: "po_fb",
    });

    const mandateFallback = stripePaymentsEvents({
      id: "evt_m_fb",
      type: "mandate.updated",
      data: {
        object: {
          id: "mandate_fb",
          status: "pending",
          payment_method: { id: "pm_obj_1" },
        },
      },
    });

    expect(mandateFallback).toEqual([
      {
        kind: "mandate",
        id: "evt_m_fb",
        mandateId: "mandate_fb",
        reference: "mandate_fb",
        status: "pending",
        paymentMethodId: "pm_obj_1",
      },
    ]);
  });
});
