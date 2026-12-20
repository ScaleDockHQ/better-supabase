import { describe, expect, it } from "vitest";

import type { InvoiceFromOrderClients } from "../../../src/blocks/invoices/actions.ts";
import type { ActionCall } from "../../../src/core/automation.ts";

import {
  invoiceFromOrderAction,
  invoiceFromOrderFactory,
} from "../../../src/blocks/invoices/actions.ts";
import { createInvoices } from "../../../src/blocks/invoices/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { dbError } from "../../../src/core/errors.ts";
import { err, ok } from "../../../src/core/result.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-16T10:00:00Z";

const INVOICE = {
  id: "i1",
  tenant_id: "org-1",
  kind: "invoice",
  title: "October",
  currency: "EUR",
  status: "draft",
  terms_days: 30,
  paid_total: "0",
  credited_total: "0",
  list_total: "4000",
  discount_total: "0",
  subtotal: "4000",
  tax_total: "0",
  total: "4000",
  balance: "0",
  overdue: false,
  lines: [],
  payments: [],
  created_at: AT,
  updated_at: AT,
};

describe("invoice conversions", () => {
  it("drafts the invoices of an order, of chosen lines for a named party", async () => {
    const t = fieldsTransport({
      invoice_from_order: () => ({
        invoices: [{ id: "i1", currency: "EUR", total: "4000" }],
        skipped: [],
      }),
    });

    const invoices = createInvoices({ transport: t });

    const made = await invoices
      .fromOrder({
        orderId: "o1",
        party: { type: "company", id: "c1" },
        lines: [{ id: "ol1", quantity: 2 }],
        title: "First delivery",
        attrs: { termsDays: 14 },
      })
      .orThrow();

    await invoices.fromOrder({ orderId: "o1" }).orThrow();

    expect(made.invoices).toEqual([
      expect.objectContaining({ id: "i1", total: money(4000n, "EUR") }),
    ]);
    expect(t.calls).toEqual([
      [
        "invoice_from_order",
        {
          order_id: "o1",
          attrs: {
            termsDays: 14,
            party: { type: "company", id: "c1" },
            lines: [{ id: "ol1", quantity: 2 }],
            title: "First delivery",
          },
        },
      ],
      ["invoice_from_order", { order_id: "o1", attrs: {} }],
    ]);
  });

  it("drafts an invoice from a contract and a bill from a purchase order", async () => {
    const t = fieldsTransport({
      invoice_from_contract: () => INVOICE,
      invoice_from_purchase_order: () => INVOICE,
    });

    const invoices = createInvoices({ transport: t });

    expect(
      (
        await invoices
          .fromContract({
            contractId: "k1",
            amount: money(4000n, "EUR"),
            taxRateBps: 2100,
          })
          .orThrow()
      ).id,
    ).toBe("i1");

    await invoices.fromContract({ contractId: "k1" }).orThrow();
    await invoices
      .fromPurchaseOrder({ purchaseOrderId: "p1", supplierReference: "S-9" })
      .orThrow();

    expect(t.calls).toEqual([
      [
        "invoice_from_contract",
        {
          contract: "k1",
          attrs: { taxRateBps: 2100, amount: "4000", currency: "EUR" },
        },
      ],
      ["invoice_from_contract", { contract: "k1", attrs: {} }],
      [
        "invoice_from_purchase_order",
        { purchase_order: "p1", attrs: { supplierReference: "S-9" } },
      ],
    ]);
  });
});

const call = (subjectId = "o1"): ActionCall => ({
  action: { kind: "invoices.from_order" },
  origin: { type: "automation", id: "r1", name: "Invoice" },
  context: {
    organizationId: "org-1",
    subjectType: "order",
    subjectId,
    cause: { causationId: "e1" },
  },
  key: "rule:r1:invoices.from_order:e1",
});

type FromOrder = InvoiceFromOrderClients["invoices"]["fromOrder"];

const refused = (hint?: string) =>
  err(dbError("conflict", "no", { ...(hint === undefined ? {} : { hint }) }));

describe("invoices.from_order", () => {
  it("creates the drafts through the organization's clients, with the cause", async () => {
    const seen: unknown[] = [];

    const action = invoiceFromOrderAction({
      clients: (tenant, cause) => {
        seen.push(tenant, cause);

        return {
          invoices: createInvoices({
            transport: fieldsTransport({
              invoice_from_order: () => ({
                invoices: [{ id: "i1", currency: "EUR", total: "1" }],
                skipped: [],
              }),
            }),
          }),
        };
      },
    });

    expect(await action.run(call())).toEqual(
      ok({ status: "created", invoiceIds: ["i1"] }),
    );
    expect(seen).toEqual(["org-1", { causationId: "e1" }]);
  });

  it("skips an order with nothing left to bill and passes other errors on", async () => {
    const run = (result: unknown, subjectId?: string) =>
      invoiceFromOrderAction({
        clients: () => ({
          invoices: {
            fromOrder: (() => Promise.resolve(result)) as unknown as FromOrder,
          },
        }),
      }).run(call(subjectId));

    const skipped = ok({ status: "skipped" });

    expect(await run(refused("INVOICE_SOURCE_BILLED"))).toEqual(skipped);
    expect(await run(refused("INVOICE_SOURCE_NOT_READY"))).toEqual(skipped);
    expect(await run(ok({ invoices: [], skipped: [] }))).toEqual(skipped);
    expect(await run(refused(), "")).toEqual(skipped);
    expect((await run(refused())).ok).toBe(false);
    expect((await run(refused("INVOICE_SOURCE_PARTY"))).ok).toBe(false);
  });

  it("names the client the registry's clients lack", async () => {
    const action = invoiceFromOrderFactory({ clients: () => ({}) });

    await expect(action.run(call())).rejects.toThrow("ACTION_CLIENTS_MISSING");
    expect(
      await invoiceFromOrderFactory({
        clients: () => ({
          invoices: {
            fromOrder: () => Promise.resolve(ok({ invoices: [], skipped: [] })),
          },
        }),
      }).run(call()),
    ).toEqual(ok({ status: "skipped" }));
  });
});
