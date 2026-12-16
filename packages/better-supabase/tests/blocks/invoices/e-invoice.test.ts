import { describe, expect, it } from "vitest";

import type {
  EInvoiceChannel,
  InvoiceResponseAnswer,
} from "../../../src/e-invoicing/index.ts";

import {
  canRecordEInvoiceResponse,
  createInvoices,
} from "../../../src/blocks/invoices/index.ts";
import { money } from "../../../src/commerce/money.ts";
import {
  eInvoiceChannelOf,
  eInvoiceFormatOf,
  fromUbl,
  peppolBis3Format,
  toUbl,
} from "../../../src/e-invoicing/index.ts";

type Row = Record<string, unknown>;

const BILL: Row = {
  id: "b1",
  tenant_id: "o",
  kind: "invoice",
  direction: "purchase",
  number: null,
  identifier: null,
  original_id: null,
  title: "S-1",
  company_type: "company",
  company_id: "c1",
  contact_type: null,
  contact_id: null,
  currency: "EUR",
  status: "draft",
  terms_days: 30,
  issued_on: null,
  due_on: null,
  paid_total: "0",
  credited_total: "0",
  paid_at: null,
  voided_at: null,
  void_reason: null,
  note: null,
  origin_type: null,
  origin_id: null,
  deposit_bps: null,
  prices_include_tax: false,
  created_by: null,
  created_at: "2026-10-15T09:00:00Z",
  updated_at: "2026-10-15T09:00:00Z",
  list_total: "1000",
  discount_total: "0",
  subtotal: "1000",
  tax_total: "0",
  total: "1000",
  balance: "1000",
  overdue: false,
  lines: [],
  payments: [],
};

const delivery = (over: Row = {}): Row => ({
  id: "d1",
  organizationId: "o",
  invoiceId: "i1",
  direction: "outbound",
  format: "peppol-bis-3",
  channel: "memory",
  messageId: "m-1",
  state: "pending",
  ...over,
});

function transport(results: Record<string, (args: Row) => unknown>) {
  const calls: [string, Row][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Row) {
      calls.push([fn, args]);
      const result = results[fn];

      return result
        ? Promise.resolve(result(args))
        : Promise.reject(new Error(`unexpected ${fn}`));
    },
  };
}

const format = {
  apiVersion: 1 as const,
  key: "fake",
  render: (
    invoice: { identifier?: string },
    context: { endpoints?: unknown },
  ) => ({
    type: "Invoice" as const,
    id: invoice.identifier ?? "",
    xml: `<Invoice>${JSON.stringify(context.endpoints)}</Invoice>`,
  }),
};

function memoryChannel(extra: Partial<EInvoiceChannel> = {}) {
  const sent: string[] = [];

  const channel: EInvoiceChannel = {
    apiVersion: 1,
    key: "memory",
    send(document, context) {
      sent.push(`${document.id}->${context.recipient.id}`);

      return Promise.resolve({ messageId: `m-${sent.length}` });
    },
    ...extra,
  };

  return { channel, sent };
}

// SAFETY: the methods read only these fields.
const invoice = (status: string) =>
  ({ id: "i1", organizationId: "o", identifier: "INV-1", status }) as never;

const buyer = { scheme: "0106", id: "12345678" };

function client(over: Record<string, (args: Row) => unknown> = {}) {
  const t = transport({
    e_invoice_endpoints: () => ({ seller: { scheme: "0106", id: "1" }, buyer }),
    list_e_invoice_deliveries: () => null,
    record_e_invoice_delivery: () => ({ created: true, delivery: delivery() }),
    set_e_invoice_delivery_state: (args) =>
      delivery({
        id: args["delivery"],
        state: args["state"],
        messageId: args["message_id"] ?? "m-1",
      }),
    ...over,
  });

  return { t, invoices: createInvoices({ transport: t }) };
}

describe("sendEInvoice", () => {
  it("renders with the stored endpoints, sends and logs the delivery", async () => {
    const { t, invoices } = client();
    const { channel, sent } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(sent).toEqual(["INV-1->12345678"]);
    expect(result.ok && result.data.delivery.state).toBe("queued");
    expect(result.ok && result.data.document.xml).toContain("12345678");

    const logged = t.calls.find(([fn]) => fn === "record_e_invoice_delivery");

    expect(logged?.[1]).toMatchObject({
      tenant: "o",
      direction: "outbound",
      channel: "memory",
      state: "ready",
      invoice: "i1",
    });
    expect(logged?.[1]["message_id"]).toBeUndefined();
    expect(logged?.[1]["document_hash"]).toMatch(/^[0-9a-f]{64}$/);

    const queued = t.calls.find(
      ([fn]) => fn === "set_e_invoice_delivery_state",
    );

    expect(queued?.[1]).toMatchObject({
      delivery: "d1",
      state: "queued",
      message_id: "m-1",
    });
  });

  it.each(["draft", "void"])("refuses a %s invoice", async (status) => {
    const { invoices } = client();
    const { channel, sent } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice(status),
      format,
      channel,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "E_INVOICE_NOT_ISSUED",
    );
    expect(sent).toHaveLength(0);
  });

  it("needs a participant id on the buyer", async () => {
    const { invoices } = client({ e_invoice_endpoints: () => ({}) });
    const { channel } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "E_INVOICE_NO_RECIPIENT",
    );
  });

  it("refuses an unreachable buyer", async () => {
    const { invoices } = client();

    const { channel, sent } = memoryChannel({
      lookup: () => Promise.resolve(false),
    });

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "E_INVOICE_RECIPIENT_UNREACHABLE",
    );
    expect(sent).toHaveLength(0);
  });

  it("refuses a second send unless resend is set", async () => {
    const { invoices } = client({
      list_e_invoice_deliveries: () => [delivery({ state: "delivered" })],
    });

    const { channel, sent } = memoryChannel();

    const first = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(first.ok ? undefined : first.error.hint).toBe(
      "E_INVOICE_ALREADY_SENT",
    );

    const again = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
      resend: true,
    });

    expect(again.ok).toBe(true);
    expect(sent).toHaveLength(1);
  });

  it("returns a failing channel as an error result", async () => {
    const { invoices } = client();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel: {
        apiVersion: 1,
        key: "down",
        send: () => Promise.reject(new Error("access point down")),
      },
    });

    expect(result.ok).toBe(false);
  });

  it("names the message id when logging fails after the send", async () => {
    const { invoices } = client({
      set_e_invoice_delivery_state: () => Promise.reject(new Error("db down")),
    });

    const { channel, sent } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(sent).toHaveLength(1);
    expect(result.ok ? undefined : result.error.message).toContain("m-1");
  });

  it("sends nothing when the ready row can't be logged", async () => {
    const { invoices } = client({
      record_e_invoice_delivery: () => Promise.reject(new Error("db down")),
    });

    const { channel, sent } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(result.ok).toBe(false);
    expect(sent).toHaveLength(0);
  });

  it("reuses a ready row a failed send left and takes the channel's state", async () => {
    const { t, invoices } = client({
      list_e_invoice_deliveries: () => [
        delivery({ id: "d9", state: "ready", messageId: null }),
      ],
    });

    const { channel } = memoryChannel({
      send: () => Promise.resolve({ messageId: "m-7", state: "pending" }),
    });

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
    });

    expect(result.ok && result.data.delivery.state).toBe("pending");
    expect(
      t.calls.filter(([fn]) => fn === "record_e_invoice_delivery"),
    ).toHaveLength(0);
    expect(
      t.calls
        .filter(([fn]) => fn === "set_e_invoice_delivery_state")
        .map(([, args]) => args),
    ).toEqual([
      { delivery: "d9", state: "queued", message_id: "m-7" },
      { delivery: "d9", state: "pending" },
    ]);
  });

  it("refuses a document the validator finds fatal, before it is logged", async () => {
    const { t, invoices } = client();
    const { channel, sent } = memoryChannel();

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
      validator: {
        apiVersion: 1,
        key: "strict",
        validate: () =>
          Promise.resolve({
            valid: false,
            validator: "strict",
            assertions: [
              {
                rule: "BR-CO-10",
                flag: "fatal",
                message: "totals",
                source: "en16931",
              },
              {
                rule: "W-1",
                flag: "warning",
                message: "note",
                source: "en16931",
              },
            ],
          }),
      },
    });

    expect(result.ok ? undefined : result.error.hint).toBe("E_INVOICE_INVALID");
    expect(result.ok ? undefined : result.error.message).toContain(
      "BR-CO-10: totals",
    );
    expect(result.ok ? "" : result.error.message).not.toContain("W-1");
    expect(sent).toHaveLength(0);
    expect(
      t.calls.filter(([fn]) => fn === "record_e_invoice_delivery"),
    ).toHaveLength(0);
  });

  it("records a delivery the channel already accepted", async () => {
    const { t, invoices } = client();

    const result = await invoices.recordEInvoiceDelivery({
      invoice: invoice("issued"),
      channel: "memory",
      format: "peppol-bis-3",
      messageId: "m-1",
    });

    expect(result.ok && result.data.messageId).toBe("m-1");
    expect(t.calls.at(-1)).toEqual([
      "record_e_invoice_delivery",
      {
        tenant: "o",
        direction: "outbound",
        channel: "memory",
        message_id: "m-1",
        format: "peppol-bis-3",
        invoice: "i1",
      },
    ]);
  });

  it("rejects another apiVersion", () => {
    expect(() =>
      // SAFETY: simulates a format built for a newer API.
      eInvoiceFormatOf({ ...format, apiVersion: 2 } as never),
    ).toThrow(TypeError);
    expect(() =>
      // SAFETY: simulates a channel built for a newer API.
      eInvoiceChannelOf({ ...memoryChannel().channel, apiVersion: 2 } as never),
    ).toThrow(TypeError);
  });
});

describe("syncEInvoices", () => {
  it("moves pending deliveries to the state the channel reports", async () => {
    const { t, invoices } = client({
      list_e_invoice_deliveries: (args) =>
        [
          delivery({ id: "d1", messageId: "m-1" }),
          delivery({ id: "d2", messageId: "m-2", state: "queued" }),
          delivery({ id: "d3", messageId: "m-3", channel: "other" }),
        ].filter((row) => row["state"] === args["state"]),
      set_e_invoice_delivery_state: (args) =>
        delivery({ id: args["delivery"], state: args["state"] }),
    });

    const { channel } = memoryChannel({
      status: (id) =>
        Promise.resolve(
          id === "m-1"
            ? { state: "delivered" }
            : { state: "rejected", reason: "unknown receiver" },
        ),
    });

    const result = await invoices.syncEInvoices({
      organizationId: "o",
      channel,
    });

    expect(result.ok && result.data).toEqual({
      checked: 2,
      moved: 2,
      delivered: 1,
      rejected: 1,
    });
    expect(
      t.calls.filter(([fn]) => fn === "set_e_invoice_delivery_state"),
    ).toHaveLength(2);
  });

  it("refuses a channel that can't report status", async () => {
    const { invoices } = client();
    const { channel } = memoryChannel();

    const result = await invoices.syncEInvoices({
      organizationId: "o",
      channel,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "E_INVOICE_CHANNEL_UNSUPPORTED",
    );
  });
});

const reader = (xml: string) => fromUbl(xml);

describe("receiveEInvoices", () => {
  it("logs unreadable documents as unmatched", async () => {
    const { t, invoices } = client({
      record_e_invoice_delivery: () => ({
        created: true,
        delivery: delivery({ direction: "inbound", state: "unmatched" }),
      }),
      set_e_invoice_delivery_state: (args) =>
        delivery({ direction: "inbound", state: args["state"] }),
    });

    const { channel } = memoryChannel({
      receive: () =>
        Promise.resolve([
          { type: "Invoice", id: "X", xml: "<nope/>", messageId: "in-1" },
        ]),
    });

    const result = await invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel,
    });

    expect(result.ok && result.data.unmatched).toHaveLength(1);
    expect(result.ok && result.data.created).toHaveLength(0);
    expect(
      t.calls.find(([fn]) => fn === "set_e_invoice_delivery_state")?.[1],
    ).toMatchObject({ state: "unmatched" });
  });

  it("skips documents already in the log", async () => {
    const { invoices } = client({
      record_e_invoice_delivery: () => ({
        created: false,
        delivery: delivery({ direction: "inbound", state: "received" }),
      }),
    });

    const { channel } = memoryChannel({
      receive: () =>
        Promise.resolve([
          { type: "Invoice", id: "X", xml: "<nope/>", messageId: "in-1" },
        ]),
    });

    const result = await invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel,
    });

    expect(result.ok && result.data.skipped).toBe(1);
  });
});

const down = () => Promise.reject(new Error("db down"));

describe("error paths", () => {
  const signal = new AbortController().signal;

  it("sendEInvoice returns endpoint and log read failures", async () => {
    const { channel, sent } = memoryChannel();

    for (const over of [
      { e_invoice_endpoints: down },
      { list_e_invoice_deliveries: down },
    ]) {
      const result = await client(over).invoices.sendEInvoice({
        invoice: invoice("issued"),
        format,
        channel,
        signal,
      });

      expect(result.ok).toBe(false);
    }

    expect(sent).toHaveLength(0);
  });

  it("sendEInvoice refuses while a send is pending and passes the signal", async () => {
    let seen: AbortSignal | undefined;

    const { invoices } = client({
      list_e_invoice_deliveries: () => [delivery({ state: "rejected" })],
    });

    const { channel } = memoryChannel({
      lookup: (_participant, context) => {
        seen = context.signal;

        return Promise.resolve(true);
      },
    });

    const result = await invoices.sendEInvoice({
      invoice: invoice("issued"),
      format,
      channel,
      signal,
    });

    expect(result.ok).toBe(true);
    expect(seen).toBe(signal);

    const pending = await client({
      list_e_invoice_deliveries: () => [delivery()],
    }).invoices.sendEInvoice({ invoice: invoice("issued"), format, channel });

    expect(pending.ok ? undefined : pending.error.hint).toBe(
      "E_INVOICE_ALREADY_SENT",
    );
  });

  it("rejects a delivery row with an unknown state", async () => {
    const { invoices } = client({
      list_e_invoice_deliveries: () => [delivery({ state: "lost" })],
    });

    const result = await invoices.eInvoiceDeliveries({
      organizationId: "o",
      state: "pending",
    });

    expect(result.ok).toBe(false);
  });

  it("syncEInvoices skips pending messages and returns failures", async () => {
    const { channel } = memoryChannel({
      status: () => Promise.resolve({ state: "pending" }),
    });

    const skipped = await client({
      list_e_invoice_deliveries: (args) =>
        args["state"] === "pending" ? [delivery()] : [],
    }).invoices.syncEInvoices({ organizationId: "o", channel, signal });

    expect(skipped.ok && skipped.data).toEqual({
      checked: 1,
      moved: 0,
      delivered: 0,
      rejected: 0,
    });

    const unread = await client({
      list_e_invoice_deliveries: down,
    }).invoices.syncEInvoices({ organizationId: "o", channel });

    expect(unread.ok).toBe(false);

    const unmoved = await client({
      list_e_invoice_deliveries: (args) =>
        args["state"] === "pending" ? [delivery()] : [],
      set_e_invoice_delivery_state: down,
    }).invoices.syncEInvoices({
      organizationId: "o",
      channel: memoryChannel({
        status: () => Promise.resolve({ state: "delivered" }),
      }).channel,
    });

    expect(unmoved.ok).toBe(false);
  });

  it("receiveEInvoices refuses a channel that can't receive", async () => {
    const result = await client().invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel: memoryChannel().channel,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "E_INVOICE_CHANNEL_UNSUPPORTED",
    );
  });

  it("receiveEInvoices returns log and state failures", async () => {
    const { channel } = memoryChannel({
      receive: () =>
        Promise.resolve([
          { type: "Invoice", id: "X", xml: "<nope/>", messageId: "in-1" },
        ]),
    });

    const unlogged = await client({
      record_e_invoice_delivery: down,
    }).invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel,
      signal,
    });

    expect(unlogged.ok).toBe(false);

    const unmoved = await client({
      set_e_invoice_delivery_state: down,
    }).invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel,
    });

    expect(unmoved.ok).toBe(false);
  });
});

describe("receiveEInvoices with a readable bill", () => {
  const seller = {
    name: "Supplier B.V.",
    endpoint: { scheme: "0106", id: "87654321" },
    address: { city: "Utrecht", country: "NL" },
  };

  const xml = toUbl(
    {
      kind: "invoice",
      identifier: "S-1",
      orderReference: "PO-1",
      issuedOn: Temporal.PlainDate.from("2026-10-01"),
      dueOn: Temporal.PlainDate.from("2026-10-31"),
      currency: "EUR",
      termsDays: 30,
      pricesIncludeTax: false,
      lines: [
        {
          description: "Paper",
          quantity: 1,
          unitAmount: money(1000n, "EUR"),
          discountBps: 0,
          taxRateBps: 0,
          taxCode: "Z",
        },
      ],
      totals: {
        listTotal: money(1000n, "EUR"),
        discountTotal: money(0n, "EUR"),
        subtotal: money(1000n, "EUR"),
        taxTotal: money(0n, "EUR"),
        total: money(1000n, "EUR"),
      },
    },
    { seller, buyer: { ...seller, name: "Us", endpoint: buyer } },
  ).xml;

  const inbound = (sender?: { scheme: string; id: string }) =>
    memoryChannel({
      receive: () =>
        Promise.resolve([
          {
            type: "Invoice",
            id: "S-1",
            xml,
            messageId: "in-1",
            ...(sender ? { sender } : {}),
          },
        ]),
    }).channel;

  const logged = () => ({
    created: true,
    delivery: delivery({ direction: "inbound", invoiceId: null }),
  });

  const setState = (args: Row) =>
    delivery({
      direction: "inbound",
      state: args["state"],
      invoiceId: args["invoice"] ?? null,
      reason: args["reason"] ?? null,
    });

  it("creates a purchase bill for the company with the sender's id", async () => {
    const { t, invoices } = client({
      record_e_invoice_delivery: logged,
      find_e_endpoint_party: () => ({ partyKind: "company", partyId: "c1" }),
      create_invoice: () => BILL,
      set_e_invoice_delivery_state: setState,
    });

    const result = await invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel: inbound(),
    });

    expect(result.ok && result.data.created).toHaveLength(1);
    expect(
      t.calls.find(([fn]) => fn === "find_e_endpoint_party")?.[1],
    ).toMatchObject({ scheme: "0106", endpoint_id: "87654321" });
    expect(
      t.calls.find(([fn]) => fn === "create_invoice")?.[1]["attrs"],
    ).toMatchObject({
      direction: "purchase",
      company: { type: "company", id: "c1" },
      supplierReference: "S-1",
    });
  });

  it("logs a sender no company has as unmatched", async () => {
    for (const party of [
      () => null,
      () => ({ partyKind: "legal_entity", partyId: "e1" }),
      down,
    ]) {
      const { invoices } = client({
        record_e_invoice_delivery: logged,
        find_e_endpoint_party: party,
        set_e_invoice_delivery_state: setState,
      });

      const result = await invoices.receiveEInvoices({
        organizationId: "o",
        readUbl: reader,
        channel: inbound({ scheme: "0106", id: "11111111" }),
      });

      expect(result.ok && result.data.unmatched[0]?.state).toBe("unmatched");
    }
  });

  it("returns create and state failures", async () => {
    const found = () => ({ partyKind: "company", partyId: "c1" });

    const uncreated = await client({
      record_e_invoice_delivery: logged,
      find_e_endpoint_party: found,
      create_invoice: down,
    }).invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel: inbound(),
    });

    expect(uncreated.ok).toBe(false);

    const unmoved = await client({
      record_e_invoice_delivery: logged,
      find_e_endpoint_party: found,
      create_invoice: () => BILL,
      set_e_invoice_delivery_state: down,
    }).invoices.receiveEInvoices({
      organizationId: "o",
      readUbl: reader,
      channel: inbound(),
    });

    expect(unmoved.ok).toBe(false);
  });

  it("logs a document the reader throws a non-error for as unmatched", async () => {
    const { invoices } = client({
      record_e_invoice_delivery: logged,
      set_e_invoice_delivery_state: setState,
    });

    const result = await invoices.receiveEInvoices({
      organizationId: "o",
      channel: inbound(),
      readUbl: (xml) =>
        fromUbl(xml, {
          xmlParser: {
            XMLParser: class {
              parse(): never {
                // oxlint-disable-next-line typescript/only-throw-error -- the reader must handle a parser that throws a non-error
                throw "broken";
              }
            },
          },
        }),
    });

    expect(result.ok && result.data.unmatched[0]?.reason).toBe(
      "unreadable document",
    );
  });
});

describe("endpoints", () => {
  it("sets and clears a participant id", async () => {
    const { t, invoices } = client({
      set_invoice_e_endpoint: (args) =>
        args["scheme"] === null
          ? null
          : { scheme: args["scheme"], id: args["endpoint_id"] },
    });

    const set = await invoices.setEInvoiceEndpoint({
      organizationId: "o",
      partyKind: "company",
      partyId: "c1",
      endpoint: buyer,
    });

    const cleared = await invoices.setEInvoiceEndpoint({
      organizationId: "o",
      partyKind: "company",
      partyId: "c1",
      endpoint: null,
    });

    expect(set.ok && set.data).toEqual(buyer);
    expect(cleared.ok && cleared.data).toBeNull();
    expect(t.calls[0]?.[1]).toMatchObject({
      party_kind: "company",
      scheme: "0106",
    });
  });

  it("refuses an OIN or GLN that fails its check before the database", async () => {
    const { t, invoices } = client({});

    const base = {
      organizationId: "o",
      partyKind: "company",
      partyId: "c1",
    } as const;

    const oin = await invoices.setEInvoiceEndpoint({
      ...base,
      endpoint: { scheme: "0190", id: "123" },
    });

    const gln = await invoices.setEInvoiceEndpoint({
      ...base,
      endpoint: { scheme: "0088", id: "8712345000009" },
    });

    expect(!oin.ok && oin.error.hint).toBe("E_INVOICE_ENDPOINT_INVALID");
    expect(!gln.ok && gln.error.hint).toBe("E_INVOICE_ENDPOINT_INVALID");
    expect(t.calls).toHaveLength(0);
  });

  it("peppolBis3Format hands the stored endpoints to parties", async () => {
    let seen: unknown;

    const bis = peppolBis3Format({
      parties: (_invoice, context) => {
        seen = context.endpoints;
        throw new Error("stop");
      },
    });

    await expect(
      Promise.resolve().then(() =>
        bis.render(invoice("issued"), {
          organizationId: "o",
          endpoints: { buyer },
        }),
      ),
    ).rejects.toThrow("stop");
    expect(seen).toEqual({ buyer });
  });
});

const recorded = (args: Row) => ({
  changed: true,
  delivery: delivery({
    id: args["delivery"],
    state: args["response_code"] === "RE" ? "rejected" : "approved",
    responseCode: args["response_code"],
    reason: args["reason"],
  }),
});

/** The fields that tie a response to invoice INV-1 of the buyer. */
const from = { sender: buyer, documentId: "INV-1" };

const numbered = () => ({ ...BILL, id: "i1", identifier: "INV-1" });

describe("applyInvoiceResponse", () => {
  it("refuses a response that is not the buyer's, or not about this invoice", async () => {
    const other = { scheme: "0106", id: "99999999" };

    for (const [over, response] of [
      [{}, { sender: other, documentId: "INV-1" }],
      [{}, { documentId: "INV-1" }],
      [{}, { sender: buyer, documentId: "INV-2" }],
      [{}, { sender: buyer }],
      [{}, { kind: "message_level_response", documentId: "INV-2" }],
      [{ direction: "inbound", state: "received" }, from],
      [{ invoiceId: null }, from],
    ] as const) {
      const { t, invoices } = client({
        find_e_invoice_delivery: () =>
          delivery({ state: "delivered", ...over }),
        get_invoice: numbered,
      });

      const applied = await invoices.applyInvoiceResponse({
        channel: "memory",
        messageId: "m-1",
        response: { code: "AP", reasons: [], ...response },
      });

      expect(applied.ok ? "" : applied.error.hint).toBe(
        "E_INVOICE_RESPONSE_MISMATCH",
      );
      expect(t.calls.map(([fn]) => fn)).not.toContain(
        "record_e_invoice_response",
      );
    }
  });

  it("reports an unknown message id, and reads that fail", async () => {
    const down = () => Promise.reject(new Error("db down"));

    const apply = (over: Record<string, (args: Row) => unknown>) =>
      client({
        find_e_invoice_delivery: () => delivery({ state: "delivered" }),
        get_invoice: numbered,
        ...over,
      }).invoices.applyInvoiceResponse({
        channel: "memory",
        messageId: "m-1",
        response: { ...from, code: "AP", reasons: [] },
      });

    const unknown = await apply({ find_e_invoice_delivery: () => null });

    expect(unknown.ok ? "" : unknown.error.hint).toBe(
      "E_INVOICE_DELIVERY_NOT_FOUND",
    );

    for (const fn of [
      "find_e_invoice_delivery",
      "get_invoice",
      "e_invoice_endpoints",
    ]) {
      expect((await apply({ [fn]: down })).ok).toBe(false);
    }
  });

  it("records the code and reasons the response gives", async () => {
    const { t, invoices } = client({
      find_e_invoice_delivery: () => delivery({ state: "delivered" }),
      get_invoice: numbered,
      record_e_invoice_response: recorded,
    });

    const applied = await invoices.applyInvoiceResponse({
      channel: "memory",
      messageId: "m-1",
      response: {
        ...from,
        code: "RE",
        reasons: [{ code: "REF", text: "Wrong PO" }],
      },
    });

    expect(applied.ok && applied.data).toMatchObject({
      changed: true,
      delivery: { state: "rejected", responseCode: "RE" },
    });
    expect(t.calls.at(-1)).toEqual([
      "record_e_invoice_response",
      { delivery: "d1", response_code: "RE", reason: "REF: Wrong PO" },
    ]);
  });

  it("records a query on an open delivery without a reason", async () => {
    const { t, invoices } = client({
      find_e_invoice_delivery: () => delivery({ state: "delivered" }),
      get_invoice: numbered,
      record_e_invoice_response: recorded,
    });

    await invoices.applyInvoiceResponse({
      channel: "memory",
      messageId: "m-1",
      response: { ...from, code: "IP", reasons: [] },
    });

    expect(t.calls.at(-1)).toEqual([
      "record_e_invoice_response",
      { delivery: "d1", response_code: "IP", reason: null },
    ]);
  });

  it("changes nothing for a response older than the one it has", async () => {
    const { t, invoices } = client({
      find_e_invoice_delivery: () =>
        delivery({ state: "approved", responseCode: "AP" }),
      get_invoice: numbered,
    });

    const applied = await invoices.applyInvoiceResponse({
      channel: "memory",
      messageId: "m-1",
      response: { ...from, code: "IP", reasons: [] },
    });

    expect(applied.ok && applied.data.changed).toBe(false);
    expect(t.calls.map(([fn]) => fn)).not.toContain(
      "record_e_invoice_response",
    );
  });

  it("takes a message level response as a delivery, not an approval", async () => {
    const { t, invoices } = client({
      find_e_invoice_delivery: () => delivery({ state: "pending" }),
      get_invoice: numbered,
    });

    await invoices.applyInvoiceResponse({
      channel: "memory",
      messageId: "m-1",
      response: { kind: "message_level_response", code: "AP", reasons: [] },
    });

    expect(t.calls.at(-1)).toEqual([
      "set_e_invoice_delivery_state",
      { delivery: "d1", state: "delivered", reason: null },
    ]);
  });
});

describe("canRecordEInvoiceResponse", () => {
  it.each([
    ["delivered", undefined, "IP", true],
    ["pending", undefined, "AP", true],
    ["delivered", "IP", "UQ", true],
    ["delivered", "UQ", "AB", false],
    ["approved", undefined, "AP", true],
    ["approved", "CA", "AP", true],
    ["approved", "AP", "PD", true],
    ["approved", "PD", "AP", false],
    ["approved", "AP", "RE", false],
    ["approved", undefined, "IP", false],
    ["rejected", undefined, "RE", true],
    ["rejected", "RE", "RE", false],
    ["received", undefined, "RE", true],
    ["ready", undefined, "AP", false],
    ["unmatched", undefined, "RE", false],
  ] as const)("from %s with %s, %s is %s", (state, responseCode, code, can) => {
    expect(
      canRecordEInvoiceResponse(
        { state, ...(responseCode === undefined ? {} : { responseCode }) },
        code,
      ),
    ).toBe(can);
  });
});

describe("respondToEInvoice", () => {
  const inbound = (over: Row = {}) =>
    delivery({
      direction: "inbound",
      invoiceId: "b1",
      state: "received",
      ...over,
    });

  const answering = (
    over: Record<string, (args: Row) => unknown> = {},
    fails = false,
  ) => {
    const answers: unknown[] = [];

    const { t, invoices } = client({
      list_e_invoice_deliveries: () => [inbound()],
      reserve_e_invoice_response: () => ({
        reserved: true,
        responseId: "r-1",
        delivery: inbound(),
      }),
      release_e_invoice_response: () => null,
      record_e_invoice_response: recorded,
      ...over,
    });

    const channel: EInvoiceChannel = {
      apiVersion: 1,
      key: "memory",
      send: () => Promise.resolve({ messageId: "m" }),
      respond: (...args) => {
        answers.push(args);

        return fails ? Promise.reject(new Error("down")) : Promise.resolve();
      },
    };

    const respond = (
      answer: InvoiceResponseAnswer,
      extra: Partial<Parameters<typeof invoices.respondToEInvoice>[0]> = {},
    ) =>
      invoices.respondToEInvoice({
        organizationId: "o",
        invoiceId: "b1",
        channel,
        answer,
        ...extra,
      });

    return { t, answers, respond };
  };

  it("sends the answer for the received document and records it", async () => {
    const { t, answers, respond } = answering();
    const { signal } = new AbortController();

    const document = {
      type: "ApplicationResponse",
      id: "r",
      xml: "<x/>",
    } as const;

    const answer = {
      code: "RE",
      reasons: [{ code: "PRI", text: "Agreed 100" }],
    } as const;

    const result = await respond(answer, { document, signal });

    expect(result.ok && result.data.delivery.responseCode).toBe("RE");
    expect(answers).toEqual([
      [
        answer,
        {
          organizationId: "o",
          messageId: "m-1",
          responseId: "r-1",
          endpoints: { seller: { scheme: "0106", id: "1" }, buyer },
          document,
          signal,
        },
      ],
    ]);
    expect(t.calls.at(-1)).toEqual([
      "record_e_invoice_response",
      { delivery: "d1", response_code: "RE", reason: "PRI: Agreed 100" },
    ]);
  });

  it("sends nothing when the database refuses the answer", async () => {
    const forbidden = {
      code: "42501",
      message: "Only the user may do this",
      hint: "ACTOR_APPROVAL_FORBIDDEN",
    };

    const { answers, respond } = answering({
      reserve_e_invoice_response: () =>
        Promise.reject(Object.assign(new Error("refused"), forbidden)),
    });

    expect((await respond({ code: "AP" })).ok).toBe(false);
    expect(answers).toEqual([]);

    const late = answering({
      reserve_e_invoice_response: () => ({
        reserved: false,
        responseId: null,
        delivery: inbound({ state: "approved", responseCode: "AP" }),
      }),
    });

    expect(await late.respond({ code: "AP" })).toMatchObject({
      ok: true,
      data: { changed: false, delivery: { state: "approved" } },
    });
    expect(late.answers).toEqual([]);
  });

  it("reserves the answer before it sends it", async () => {
    const { t, respond } = answering();

    await respond({ code: "AP" }, { replaceUnsent: true });

    expect(t.calls.slice(-2)).toEqual([
      [
        "reserve_e_invoice_response",
        { delivery: "d1", response_code: "AP", replace_unsent: true },
      ],
      [
        "record_e_invoice_response",
        { delivery: "d1", response_code: "AP", reason: "" },
      ],
    ]);
  });

  it("sends nothing twice, or against the answer already given", async () => {
    const { answers, respond } = answering({
      list_e_invoice_deliveries: () => [
        inbound({ state: "approved", responseCode: "AP" }),
      ],
    });

    const again = await respond({ code: "AP" });
    const turn = await respond({ code: "RE", reasons: [{ code: "PRI" }] });

    expect(again.ok && again.data.changed).toBe(false);
    expect(turn.ok && turn.data.changed).toBe(false);
    expect(answers).toEqual([]);
  });

  it("refuses an answer the profile refuses, and a channel that can't answer", async () => {
    const { t, respond } = answering();
    const bare = await respond({ code: "RE" });

    const mute = await respond(
      { code: "AP" },
      {
        channel: {
          apiVersion: 1,
          key: "mute",
          send: () => Promise.resolve({ messageId: "m" }),
        },
      },
    );

    expect(bare.ok ? "" : bare.error.hint).toBe("E_INVOICE_RESPONSE_INVALID");
    expect(mute.ok ? "" : mute.error.hint).toBe(
      "E_INVOICE_CHANNEL_UNSUPPORTED",
    );
    expect(t.calls).toEqual([]);
  });

  it("reports a bill that was not received, and reads that fail", async () => {
    const down = () => Promise.reject(new Error("db down"));

    const missing = await answering({
      list_e_invoice_deliveries: () => [inbound({ channel: "other" })],
    }).respond({ code: "AP" });

    expect(missing.ok ? "" : missing.error.hint).toBe(
      "E_INVOICE_DELIVERY_NOT_FOUND",
    );

    for (const fn of ["list_e_invoice_deliveries", "e_invoice_endpoints"]) {
      const { answers, respond } = answering({ [fn]: down });

      expect((await respond({ code: "AP" })).ok).toBe(false);
      expect(answers).toEqual([]);
    }
  });

  it("releases and records nothing when the access point refuses the answer", async () => {
    const { t, respond } = answering({}, true);
    const result = await respond({ code: "AP" });

    expect(result.ok).toBe(false);
    expect(t.calls.at(-1)).toEqual([
      "release_e_invoice_response",
      { delivery: "d1", response_id: "r-1" },
    ]);
    expect(t.calls.map(([fn]) => fn)).not.toContain(
      "record_e_invoice_response",
    );
  });

  it("says the answer went out when logging it fails", async () => {
    const { respond } = answering({
      record_e_invoice_response: () => Promise.reject(new Error("db down")),
    });

    const result = await respond({ code: "AP" });

    expect(result.ok ? "" : result.error.message).toContain(
      "memory sent the AP response, but logging it failed",
    );
  });
});

describe("acceptEInvoice", () => {
  const received = (over: Row = {}) =>
    delivery({
      direction: "inbound",
      invoiceId: "b1",
      state: "received",
      ...over,
    });

  it("issues the draft bill and approves the received document", async () => {
    const { t, invoices } = client({
      list_e_invoice_deliveries: () => [received()],
      accept_e_invoice: () => ({
        invoice: { ...BILL, status: "issued" },
        delivery: received({ state: "approved" }),
      }),
    });

    const accepted = await invoices.acceptEInvoice({
      organizationId: "o",
      invoiceId: "b1",
    });

    expect(accepted.ok && accepted.data.delivery.state).toBe("approved");
    expect(accepted.ok && accepted.data.invoice.status).toBe("issued");
    expect(t.calls.map(([fn]) => fn)).toEqual([
      "list_e_invoice_deliveries",
      "accept_e_invoice",
    ]);
  });

  it("refuses a bill that was not received over the network", async () => {
    const { invoices } = client({ list_e_invoice_deliveries: () => [] });

    const accepted = await invoices.acceptEInvoice({
      organizationId: "o",
      invoiceId: "b1",
    });

    expect(!accepted.ok && accepted.error.hint).toBe(
      "E_INVOICE_DELIVERY_NOT_FOUND",
    );
  });

  it("refuses a document that was already accepted", async () => {
    const { t, invoices } = client({
      list_e_invoice_deliveries: () => [received({ state: "approved" })],
    });

    const accepted = await invoices.acceptEInvoice({
      organizationId: "o",
      invoiceId: "b1",
    });

    expect(!accepted.ok && accepted.error.hint).toBe("E_INVOICE_STATE_INVALID");
    expect(t.calls.some(([fn]) => fn === "accept_e_invoice")).toBe(false);
  });
});
