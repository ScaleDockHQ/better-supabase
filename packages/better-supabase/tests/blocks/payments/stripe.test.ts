import { describe, expect, it } from "vitest";

import { stripePaymentsEvents } from "../../../src/blocks/payments/index.ts";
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
});
