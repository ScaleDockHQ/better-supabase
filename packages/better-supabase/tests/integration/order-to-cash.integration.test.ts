import { afterAll, describe, expect, it } from "vitest";

import type {
  Payment as ProviderPayment,
  PaymentProvider,
} from "../../src/commerce/payments.ts";
import type { FlowConnection } from "../../src/testing/flow.ts";

import {
  blockActions,
  createAutomations,
} from "../../src/blocks/automations/index.ts";
import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createDeals } from "../../src/blocks/deals/index.ts";
import { createDocumentLinks } from "../../src/blocks/document-links/index.ts";
import {
  createInvoices,
  invoicesBlock,
} from "../../src/blocks/invoices/index.ts";
import { createOrders, ordersBlock } from "../../src/blocks/orders/index.ts";
import { createOutbox } from "../../src/blocks/outbox/index.ts";
import { createPayments } from "../../src/blocks/payments/index.ts";
import { createQuotes, quotesBlock } from "../../src/blocks/quotes/index.ts";
import { createRelations } from "../../src/blocks/relations/index.ts";
import { money } from "../../src/commerce/money.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import { testFlow } from "../../src/testing/flow.ts";
import { dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const eur = (amount: bigint) => money(amount, "EUR");

// The fixture's Acme and its people.
const ACME = "00000000-0000-4000-8000-000000000001";

const person = (id: string, tenant: string) => ({
  sub: `00000000-0000-4000-8000-0000000000${id}`,
  role: "authenticated",
  app_metadata: { tenant_id: tenant },
});

const USERS = {
  seller: person("a1", ACME),
  member: person("a2", ACME),
  stranger: person("a3", "00000000-0000-4000-8000-000000000002"),
};

/** A provider that waits for the payer and never uses the network. */
const provider: PaymentProvider = {
  apiVersion: 1,
  name: "fake",
  createPayment: (input) => {
    const payment: ProviderPayment = {
      id: "pi_flow",
      provider: "fake",
      status: "requires_action",
      amount: input.amount,
      captured: money(0n, input.amount.currency),
      refunded: money(0n, input.amount.currency),
      metadata: {},
      reference: input.reference,
    };

    return AsyncResult.ok(payment);
  },
  capture: () => Promise.reject(new Error("not used")) as never,
  refund: () => Promise.reject(new Error("not used")) as never,
  parseWebhook: () => AsyncResult.ok([]),
};

const blocks = ({ transport, tenant }: FlowConnection) => {
  const options = { transport, tenant: () => tenant };

  return {
    automations: createAutomations(options),
    contacts: createContacts(options),
    deals: createDeals(options),
    documentLinks: createDocumentLinks(options),
    invoices: createInvoices(options),
    orders: createOrders(options),
    outbox: createOutbox({ ...options, source: "/flow" }),
    payments: createPayments({ ...options, provider }),
    quotes: createQuotes(options),
    relations: createRelations(options),
  };
};

describe.skipIf(!live)("order to cash", () => {
  const postgres = createPostgres({ connectionString: dbUrl, max: 2 });

  afterAll(() => postgres.end());

  const flow = {
    postgres,
    tenant: ACME,
    users: USERS,
    blocks,
    actions: (clients: Parameters<typeof blockActions>[1]["clients"]) =>
      blockActions({ quotesBlock, ordersBlock, invoicesBlock }, { clients }),
  };

  it("takes a deal to a paid invoice and traces the payment back to it", async () => {
    await testFlow(flow, async (t) => {
      const seller = t.as("seller");

      for (const rule of await seller.automations
        .list({ organizationId: t.tenant })
        .orThrow()) {
        if (
          [
            "quotes.deal_to_quote",
            "quotes.quote_to_order",
            "invoices.order_to_invoice",
          ].includes(rule.defaultKey ?? "")
        ) {
          await seller.automations
            .setEnabled({ id: rule.id, enabled: true })
            .orThrow();
        }
      }

      const company = await seller.contacts
        .saveCompany({ organizationId: t.tenant, input: { name: "Flow BV" } })
        .orThrow();

      const deal = await seller.deals
        .create({
          organizationId: t.tenant,
          input: {
            name: "Chairs",
            closeOn: Temporal.PlainDate.from("2099-01-01"),
            amount: eur(40_000n),
            company: { type: "company", id: company.id },
          },
        })
        .orThrow();

      await seller.deals.win({ dealId: deal.id }).orThrow();
      await t.drain();

      const [quoted] = (await t.trace({ type: "deal", id: deal.id }, "targets"))
        .documents;

      expect(quoted).toMatchObject({ type: "quote" });

      const quoteId = quoted?.id ?? "";

      await seller.quotes.send({ quoteId }).orThrow();
      await seller.quotes.decide({ quoteId, decision: "accepted" }).orThrow();
      await t.drain();

      const order = (
        await t.trace({ type: "deal", id: deal.id }, "targets")
      ).documents.find((document) => document.type === "order");

      const parcel = await seller.orders
        .createFulfillment({ orderId: order?.id ?? "" })
        .orThrow();

      await seller.orders
        .shipFulfillment({ fulfillmentId: parcel.id })
        .orThrow();
      await seller.orders.deliverFulfillment(parcel.id).orThrow();
      await t.drain();

      const drafted = (
        await t.trace({ type: "deal", id: deal.id }, "targets")
      ).documents.find((document) => document.type === "invoice");

      const invoice = await seller.invoices
        .issue({ invoiceId: drafted?.id ?? "" })
        .orThrow();

      expect(invoice.totals.total).toEqual(eur(40_000n));

      const { payment } = await seller.payments
        .pay({
          payable: { type: "invoice", id: invoice.id },
          amount: invoice.totals.total,
          idempotencyKey: "flow-1",
        })
        .orThrow();

      // The provider's webhook, as the app's route applies it.
      await t.service.payments
        .applyEvent({
          kind: "payment",
          event: {
            id: "evt_flow",
            type: "payment.succeeded",
            paymentId: "pi_flow",
            occurredAt: Temporal.Now.instant(),
            amount: invoice.totals.total,
          },
        })
        .orThrow();

      expect((await seller.invoices.get(invoice.id).orThrow()).balance).toEqual(
        eur(0n),
      );
      await t.expectTrace({ type: "payment", id: payment.id }, [
        "invoice",
        "order",
        "quote",
        "deal",
      ]);
      await t.expectEvents([
        "deal.closed",
        "quote.created",
        "quote.accepted",
        "order.placed",
        "order.fulfilled",
        "invoice.created",
        "invoice.issued",
        "payment.created",
        "payment.succeeded",
        "invoice.paid",
      ]);

      // Each document names the event that made it.
      const events = await t.events();
      const closed = events.find((event) => event.type === "deal.closed");

      expect(
        events.find((event) => event.type === "quote.created")?.causationId,
      ).toBe(closed?.id);

      // The trace under another organization's row level security.
      const foreign = await t
        .as("stranger")
        .documentLinks.trace({ document: { type: "payment", id: payment.id } });

      expect(foreign.ok).toBe(false);
    });
  });
});
