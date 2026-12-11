import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createInvoices } from "../../../src/blocks/invoices/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const ROW = {
  id: "i1",
  tenant_id: "o",
  kind: "invoice",
  number: null,
  identifier: "DRAFT",
  title: "October",
  currency: "EUR",
  status: "draft",
  paid_total: "0",
  credited_total: "0",
  created_at: "2026-10-15T09:00:00Z",
  updated_at: "2026-10-15T09:00:00.123456Z",
  list_total: "0",
  discount_total: "0",
  subtotal: "0",
  tax_total: "0",
  total: "0",
  balance: "0",
  lines: [],
  payments: [],
};

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

function claims(
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "holder" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
}

describe("invoices write safety", () => {
  it("reads updatedAt and sends expectedVersion with an update", async () => {
    const t = transport({ create_invoice: ROW, update_invoice: ROW });
    const invoices = createInvoices({ transport: t });

    const created = await invoices
      .create({ organizationId: "o", input: { title: "October" } })
      .orThrow();

    expect(created.updatedAt?.toString()).toBe("2026-10-15T09:00:00.123456Z");

    await invoices
      .update({
        invoiceId: "i1",
        patch: { title: "New", expectedVersion: created.updatedAt },
      })
      .orThrow();

    expect(t.calls.at(-1)).toEqual([
      "update_invoice",
      {
        invoice: "i1",
        attrs: { title: "New", expectedVersion: "2026-10-15T09:00:00.123456Z" },
      },
    ]);
  });

  it("claims the key of a create and stores the raw response", async () => {
    const claimed = claims("started");
    const t = transport({ create_invoice: ROW });
    const invoices = createInvoices({ transport: t, idempotency: claimed });

    await invoices
      .create({
        organizationId: "o",
        input: { title: "October" },
        idempotencyKey: "k1",
      })
      .orThrow();

    expect(claimed.log).toEqual(["complete"]);
    expect(t.calls).toHaveLength(1);
  });

  it("answers a replay without calling the database", async () => {
    const t = transport({});

    const invoices = createInvoices({
      transport: t,
      idempotency: claims("replay", ROW),
    });

    const replayed = await invoices
      .create({
        organizationId: "o",
        input: { title: "October" },
        idempotencyKey: "k1",
      })
      .orThrow();

    expect(replayed.id).toBe("i1");
    expect(t.calls).toEqual([]);
  });

  it("refuses a key without the idempotency option", async () => {
    const t = transport({});

    const result = await createInvoices({ transport: t }).create({
      organizationId: "o",
      input: { title: "October" },
      idempotencyKey: "k1",
    });

    expect(!result.ok && result.error.hint).toBe("IDEMPOTENCY_NOT_CONFIGURED");
    expect(t.calls).toEqual([]);
  });
});
