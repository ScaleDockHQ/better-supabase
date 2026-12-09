import { describe, expect, it } from "vitest";

import type { EInvoiceChannel } from "../../../src/e-invoicing/index.ts";

import {
  canMoveEInvoiceDelivery,
  createInvoices,
} from "../../../src/blocks/invoices/index.ts";

type Row = Record<string, unknown>;

function client(results: Record<string, (args: Row) => unknown>) {
  const calls: [string, Row][] = [];

  const invoices = createInvoices({
    transport: {
      call(_schema: string, fn: string, args: Row) {
        calls.push([fn, args]);
        const result = results[fn];

        return result
          ? Promise.resolve(result(args))
          : Promise.reject(new Error(`unexpected ${fn}`));
      },
    },
  });

  return { calls, invoices };
}

const delivery = (over: Row = {}): Row => ({
  id: "d1",
  organizationId: "o",
  invoiceId: "i1",
  direction: "outbound",
  channel: "ap",
  messageId: "m-1",
  state: "queued",
  retentionRequired: true,
  ...over,
});

const registration = (over: Row = {}): Row => ({
  partyKind: "organization",
  partyId: "o",
  scheme: "0106",
  id: "12345678",
  registration: "not_registered",
  channel: null,
  reason: null,
  updatedAt: "2026-12-01T10:00:00Z",
  ...over,
});

const channel = (extra: Partial<EInvoiceChannel> = {}): EInvoiceChannel => ({
  apiVersion: 1,
  key: "ap",
  send: () => Promise.resolve({ messageId: "m" }),
  ...extra,
});

describe("the delivery transitions", () => {
  it("move forward only", () => {
    expect(canMoveEInvoiceDelivery("ready", "queued")).toBe(true);
    expect(canMoveEInvoiceDelivery("queued", "delivered")).toBe(true);
    expect(canMoveEInvoiceDelivery("delivered", "approved")).toBe(true);
    expect(canMoveEInvoiceDelivery("delivered", "pending")).toBe(false);
    expect(canMoveEInvoiceDelivery("approved", "rejected")).toBe(false);
    expect(canMoveEInvoiceDelivery("received", "approved")).toBe(true);
  });
});

describe("applyEInvoiceStatus", () => {
  it("moves the delivery a message id names", async () => {
    const { calls, invoices } = client({
      find_e_invoice_delivery: () => delivery(),
      set_e_invoice_delivery_state: (args) =>
        delivery({ state: args["state"], reason: args["reason"] }),
    });

    const result = await invoices.applyEInvoiceStatus({
      channel: "ap",
      messageId: "m-1",
      state: "rejected",
      reason: "unknown receiver",
    });

    expect(result.ok && result.data.changed).toBe(true);
    expect(result.ok && result.data.delivery.reason).toBe("unknown receiver");
    expect(calls[0]).toEqual([
      "find_e_invoice_delivery",
      { channel: "ap", message_id: "m-1", tenant: null },
    ]);
  });

  it("ignores an older state and passes the organization", async () => {
    const { calls, invoices } = client({
      find_e_invoice_delivery: () => delivery({ state: "delivered" }),
    });

    const result = await invoices.applyEInvoiceStatus({
      channel: "ap",
      messageId: "m-1",
      state: "pending",
      organizationId: "o",
    });

    expect(result.ok && result.data.changed).toBe(false);
    expect(calls).toHaveLength(1);
    expect(calls[0]?.[1]["tenant"]).toBe("o");
  });

  it("returns an unknown message as not found, and read failures", async () => {
    const missing = await client({
      find_e_invoice_delivery: () => null,
    }).invoices.applyEInvoiceStatus({
      channel: "ap",
      messageId: "nope",
      state: "delivered",
    });

    expect(missing.ok ? undefined : missing.error.hint).toBe(
      "E_INVOICE_DELIVERY_NOT_FOUND",
    );
    expect(missing.ok ? undefined : missing.error.status).toBe(404);

    const down = await client({
      find_e_invoice_delivery: () => Promise.reject(new Error("db down")),
    }).invoices.applyEInvoiceStatus({
      channel: "ap",
      messageId: "m",
      state: "delivered",
    });

    expect(down.ok).toBe(false);
  });
});

describe("findEInvoiceParty", () => {
  it("returns the party and its organization", async () => {
    const { calls, invoices } = client({
      find_e_endpoint_party: () => ({
        organizationId: "o",
        partyKind: "legal_entity",
        partyId: "e1",
      }),
    });

    const found = await invoices.findEInvoiceParty({
      endpoint: { scheme: "0106", id: "1" },
    });

    expect(found.ok && found.data).toEqual({
      organizationId: "o",
      partyKind: "legal_entity",
      partyId: "e1",
    });
    expect(calls[0]?.[1]).toEqual({
      tenant: null,
      scheme: "0106",
      endpoint_id: "1",
    });
  });

  it("returns undefined for no party or an unknown kind", async () => {
    for (const answer of [null, { partyKind: "ghost", partyId: "x" }]) {
      const found = await client({
        find_e_endpoint_party: () => answer,
      }).invoices.findEInvoiceParty({
        endpoint: { scheme: "0106", id: "1" },
        organizationId: "o",
      });

      expect(found.ok && found.data).toBeUndefined();
    }
  });
});

describe("registration", () => {
  it("registers a party at the channel and records the answer", async () => {
    let seen: unknown;

    const { calls, invoices } = client({
      list_e_invoice_registrations: () => [
        registration(),
        registration({ partyKind: "legal_entity", partyId: "e1" }),
      ],
      set_e_invoice_registration: (args) =>
        registration({
          registration: args["registration"],
          channel: args["channel"],
          reason: args["reason"],
        }),
    });

    const result = await invoices.registerEInvoiceParticipant({
      organizationId: "o",
      partyKind: "organization",
      partyId: "o",
      name: "Acme",
      country: "NL",
      channel: channel({
        register: (endpoint, context) => {
          seen = {
            endpoint,
            role: context.role,
            name: context.name,
            country: context.country,
          };

          return Promise.resolve({
            state: "smp_registration",
            reason: "KVK check",
          });
        },
      }),
    });

    expect(seen).toEqual({
      endpoint: { scheme: "0106", id: "12345678" },
      role: "receiver",
      name: "Acme",
      country: "NL",
    });
    expect(result.ok && result.data).toMatchObject({
      registration: "smp_registration",
      channel: "ap",
      reason: "KVK check",
    });
    expect(calls.at(-1)?.[1]).toMatchObject({
      tenant: "o",
      party_kind: "organization",
      party_id: "o",
      registration: "smp_registration",
    });
  });

  it("needs a participant id and a channel that registers", async () => {
    const { invoices } = client({ list_e_invoice_registrations: () => null });

    const noRegister = await invoices.registerEInvoiceParticipant({
      organizationId: "o",
      partyKind: "organization",
      partyId: "o",
      channel: channel(),
    });

    expect(noRegister.ok ? undefined : noRegister.error.hint).toBe(
      "E_INVOICE_CHANNEL_UNSUPPORTED",
    );

    const noEndpoint = await invoices.registerEInvoiceParticipant({
      organizationId: "o",
      partyKind: "legal_entity",
      partyId: "e9",
      role: "sender",
      channel: channel({
        register: () => Promise.resolve({ state: "sender" }),
      }),
    });

    expect(noEndpoint.ok ? undefined : noEndpoint.error.hint).toBe(
      "E_INVOICE_ENDPOINT_MISSING",
    );

    const unreadable = await client({
      list_e_invoice_registrations: () => Promise.reject(new Error("down")),
    }).invoices.registerEInvoiceParticipant({
      organizationId: "o",
      partyKind: "organization",
      partyId: "o",
      channel: channel({
        register: () => Promise.resolve({ state: "sender" }),
      }),
    });

    expect(unreadable.ok).toBe(false);
  });

  it("syncs the parties registered at the channel", async () => {
    const asked: string[] = [];

    const { calls, invoices } = client({
      list_e_invoice_registrations: () => [
        registration({ registration: "smp_registration", channel: "ap" }),
        registration({
          partyKind: "legal_entity",
          partyId: "e1",
          id: "2",
          registration: "receiver",
          channel: "ap",
        }),
        registration({ partyId: "x", channel: "other" }),
      ],
      set_e_invoice_registration: (args) =>
        registration({ registration: args["registration"], channel: "ap" }),
    });

    const result = await invoices.syncEInvoiceRegistrations({
      organizationId: "o",
      channel: channel({
        registration: (endpoint) => {
          asked.push(endpoint.id);

          return Promise.resolve({ state: "receiver" });
        },
      }),
    });

    expect(asked).toEqual(["12345678", "2"]);
    expect(result.ok && result.data.map((row) => row.registration)).toEqual([
      "receiver",
      "receiver",
    ]);
    expect(
      calls.filter(([fn]) => fn === "set_e_invoice_registration"),
    ).toHaveLength(1);
  });

  it("returns sync failures", async () => {
    const unsupported = await client({}).invoices.syncEInvoiceRegistrations({
      organizationId: "o",
      channel: channel(),
    });

    expect(unsupported.ok ? undefined : unsupported.error.hint).toBe(
      "E_INVOICE_CHANNEL_UNSUPPORTED",
    );

    const reporting = channel({
      registration: () =>
        Promise.resolve({ state: "rejected", reason: "revoked" }),
    });

    const unread = await client({
      list_e_invoice_registrations: () => Promise.reject(new Error("down")),
    }).invoices.syncEInvoiceRegistrations({
      organizationId: "o",
      channel: reporting,
      signal: new AbortController().signal,
    });

    expect(unread.ok).toBe(false);

    const unsaved = await client({
      list_e_invoice_registrations: () => [registration({ channel: "ap" })],
      set_e_invoice_registration: () => Promise.reject(new Error("down")),
    }).invoices.syncEInvoiceRegistrations({
      organizationId: "o",
      channel: reporting,
    });

    expect(unsaved.ok).toBe(false);
  });

  it("refuses an unknown registration state from the database", async () => {
    const result = await client({
      list_e_invoice_registrations: () => [
        registration({ registration: "maybe" }),
      ],
    }).invoices.eInvoiceRegistrations("o");

    expect(result.ok).toBe(false);
  });
});
