import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import { directDebitBatch } from "../../../src/blocks/banking/direct-debits.ts";
import {
  createPayments,
  DEFAULT_MANDATE_RETRY,
  reversalRetryable,
} from "../../../src/blocks/payments/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-11T10:00:00Z";
const MANDATE_ID = "00000000-0000-4000-8000-0000000000c1";
const PAYMENT_ID = "00000000-0000-4000-8000-0000000000a1";
const INVOICE = { type: "invoice", id: "00000000-0000-4000-8000-0000000000b1" };

const MANDATE = {
  id: MANDATE_ID,
  organizationId: "org-1",
  payerType: "company",
  payerId: "c1",
  provider: null,
  reference: "MND-1",
  scheme: "sepa_core",
  signedOn: "2026-12-11",
  debtorName: "Bakker",
  debtorIban: "NL02ABNA0123456789",
  debtorBic: null,
  oneOff: false,
  status: "pending",
  sequence: "FRST",
  collections: 0,
  lastCollectedOn: null,
  final: false,
  firstPaymentId: null,
  activatedAt: null,
  revokedOn: null,
  revokedReason: null,
  retryAfterDays: 3,
  retryMaxAttempts: 3,
  retryAttempts: 0,
  reversedOn: null,
  nextRetryOn: null,
  requestDue: false,
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const PAYMENT = {
  id: PAYMENT_ID,
  organizationId: "org-1",
  subjectType: INVOICE.type,
  subjectId: INVOICE.id,
  provider: "fake",
  reference: null,
  idempotencyKey: "k",
  amount: "1",
  currency: "EUR",
  captured: "0",
  refunded: "0",
  status: "requires_action",
  captureMethod: "automatic",
  metadata: {},
  createdAt: AT,
  updatedAt: AT,
};

const provider = {
  apiVersion: 3 as const,
  name: "fake",
  createPayment: () =>
    AsyncResult.ok({
      id: "pi_1",
      provider: "fake",
      status: "requires_action" as const,
      amount: money(1n, "EUR"),
      captured: money(0n, "EUR"),
      refunded: money(0n, "EUR"),
      reference: PAYMENT_ID,
      clientSecret: "secret",
      metadata: {},
    }),
  capture: () => AsyncResult.err(new Error("unused") as never),
  refund: () => AsyncResult.err(new Error("unused") as never),
  parseWebhook: () => AsyncResult.ok([]),
  createMandate: () => AsyncResult.err(new Error("unused") as never),
  listPaymentMethods: () => AsyncResult.ok([]),
  setDefaultMethod: () => AsyncResult.err(new Error("unused") as never),
  chargeSavedMethod: () => AsyncResult.err(new Error("unused") as never),
};

describe("payment mandates", () => {
  it("captures a mandate through a first small payment and links the two", async () => {
    const transport = fieldsTransport({
      create_payment_mandate: () => MANDATE,
      open_payment: () => PAYMENT,
      sync_payment: () => PAYMENT,
      link_payment_mandate: () => ({ ...MANDATE, firstPaymentId: PAYMENT_ID }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const captured = await payments
      .captureMandate({
        payer: { type: "company", id: "c1" },
        payable: INVOICE,
        debtorName: "Bakker",
        debtorIban: "nl02 abna 0123 4567 89",
        reference: "MND-1",
        idempotencyKey: "first-1",
      })
      .orThrow();

    expect(captured.mandate.firstPaymentId).toBe(PAYMENT_ID);
    expect(captured.payment.clientSecret).toBe("secret");
    expect(transport.calls.map(([fn]) => fn)).toEqual([
      "create_payment_mandate",
      "open_payment",
      "sync_payment",
      "link_payment_mandate",
    ]);
    expect(transport.calls[0]?.[1]).toMatchObject({
      mandate: { retryAfterDays: 3, retryMaxAttempts: 3, activated: false },
    });
    expect(transport.calls[1]?.[1]).toMatchObject({ amount: "1" });
  });

  it("takes the retry policy from the option and refuses a bad IBAN or reference", async () => {
    const transport = fieldsTransport({
      create_payment_mandate: () => MANDATE,
    });

    const payments = createPayments({
      transport,
      tenant: "org-1",
      mandateRetry: { afterDays: 5 },
    });

    await payments
      .saveMandate({
        payer: { type: "company", id: "c1" },
        debtorName: "Bakker",
        debtorIban: "NL02ABNA0123456789",
      })
      .orThrow();

    expect(transport.calls[0]?.[1]).toMatchObject({
      mandate: {
        retryAfterDays: 5,
        retryMaxAttempts: DEFAULT_MANDATE_RETRY.maxAttempts,
      },
    });

    const bad = await payments.saveMandate({
      payer: { type: "company", id: "c1" },
      debtorName: "Bakker",
      debtorIban: "NL02",
    });

    expect(bad.ok).toBe(false);

    const spaced = await payments.saveMandate({
      payer: { type: "company", id: "c1" },
      debtorName: "Bakker",
      debtorIban: "NL02ABNA0123456789",
      reference: "has space",
    });

    expect(spaced.ok).toBe(false);
    expect(transport.calls).toHaveLength(1);
  });

  it("opens a payment request once the retries are spent", async () => {
    const results = {
      reverse_payment_mandate_collection: (args: Record<string, unknown>) => ({
        ...MANDATE,
        status: "active",
        collections: 4,
        retryAttempts: 3,
        reversedOn: "2026-12-01",
        requestDue: args["retryable"] === true,
      }),
      open_payment: () => PAYMENT,
      sync_payment: () => PAYMENT,
    };

    const transport = fieldsTransport(results);
    const payments = createPayments({ transport, tenant: "org-1", provider });

    const done = await payments
      .reverseMandateCollection({
        mandateId: MANDATE_ID,
        reversedOn: "2026-12-01",
        request: { payable: INVOICE, amount: money(2500n, "EUR") },
      })
      .orThrow();

    expect(done.request?.clientSecret).toBe("secret");
    expect(transport.calls[0]?.[1]).toMatchObject({ retryable: true });
    expect(transport.calls[1]?.[1]).toMatchObject({
      idempotency_key: `mandate-request:${MANDATE_ID}:2026-12-01`,
      amount: "2500",
    });
  });

  it("opens no request while a retry is scheduled", async () => {
    const transport = fieldsTransport({
      reverse_payment_mandate_collection: () => ({
        ...MANDATE,
        status: "active",
        collections: 1,
        retryAttempts: 1,
        nextRetryOn: "2026-12-04",
      }),
    });

    const payments = createPayments({ transport, tenant: "org-1", provider });

    const done = await payments
      .reverseMandateCollection({
        mandateId: MANDATE_ID,
        request: { payable: INVOICE, amount: money(2500n, "EUR") },
      })
      .orThrow();

    expect(done.request).toBeUndefined();
    expect(done.mandate.nextRetryOn?.toString()).toBe("2026-12-04");
    expect(transport.calls).toHaveLength(1);
  });

  it("retries only a short balance or an unknown reason", () => {
    expect(reversalRetryable(undefined)).toBe(true);
    expect(reversalRetryable("insufficient_funds")).toBe(true);
    expect(reversalRetryable("account_closed")).toBe(false);
    expect(reversalRetryable("no_mandate")).toBe(false);
    expect(reversalRetryable("refund_requested")).toBe(false);
  });

  it("hands a stored mandate to directDebitBatch", async () => {
    const transport = fieldsTransport({
      get_payment_mandate: () => ({ ...MANDATE, status: "active" }),
    });

    const payments = createPayments({ transport, tenant: "org-1" });

    const mandate = await payments
      .getMandate({ mandateId: MANDATE_ID })
      .orThrow();

    const batch = directDebitBatch({
      file: {
        messageId: "DD-1",
        createdAt: Temporal.Instant.from(AT),
        collectionOn: "2026-12-20",
        creditorName: "Acme B.V.",
        creditorIban: "NL91ABNA0417164300",
        creditorId: "NL98ZZZ123456780000",
      },
      collections: [
        { mandate, endToEndId: "INV-1", amount: money(2500n, "EUR") },
      ],
    });

    expect(batch.debits[0]?.sequence).toBe("FRST");
    expect(batch.xml).toContain("<MndtId>MND-1</MndtId>");
    expect(batch.mandates[0]?.collections).toBe(1);
  });
});
