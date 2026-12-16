import { describe, expect, it } from "vitest";

import type {
  EInvoiceChannel,
  InvoiceResponseCode,
} from "../../src/e-invoicing/index.ts";
import type { FetchCall } from "../cli/fixtures/fake-fetch.ts";

import { eInvoiceResponseState } from "../../src/blocks/invoices/e-delivery-states.ts";
import {
  canRecordEInvoiceResponse,
  createInvoices,
  E_INVOICE_DELIVERY_TRANSITIONS,
} from "../../src/blocks/invoices/index.ts";
import { money } from "../../src/commerce/money.ts";
import { hmacHex } from "../../src/core/hmac.ts";
import { econnectChannel } from "../../src/e-invoicing/econnect/index.ts";
import {
  eInvoiceWebhook,
  fromUbl,
  toUbl,
} from "../../src/e-invoicing/index.ts";
import { testEInvoiceChannel } from "../../src/testing/index.ts";
import { fakeFetch } from "../cli/fixtures/fake-fetch.ts";

type Row = Record<string, unknown>;

const ORG = "o";
const OUR = { scheme: "0106", id: "11111111" };
const BUYER = { scheme: "0106", id: "22222222" };
const SUPPLIER = { scheme: "0106", id: "87654321" };
const SECRET = "hook-secret";
const NOW = Date.parse("2026-12-09T10:00:00Z");

const BILL: Row = {
  id: "b1",
  tenant_id: ORG,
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

type State = keyof typeof E_INVOICE_DELIVERY_TRANSITIONS;

const absent = (value: unknown): boolean =>
  value === null || value === undefined;

/**
 * The e-invoice functions of the invoices module over memory, with the same
 * transitions, so a flow runs end to end without Postgres (the pgTAP test
 * `invoice_e_delivery.test.sql` covers the SQL itself).
 */
function store() {
  const rows: Row[] = [];
  const created: Row[] = [];

  const json = (row: Row): Row => ({ ...row });

  const results: Record<string, (args: Row) => unknown> = {
    e_invoice_endpoints: () => ({ seller: OUR, buyer: BUYER }),
    list_e_invoice_deliveries: (args) =>
      rows
        .filter(
          (row) =>
            (absent(args["direction"]) ||
              row["direction"] === args["direction"]) &&
            (absent(args["state"]) || row["state"] === args["state"]) &&
            (absent(args["invoice"]) || row["invoiceId"] === args["invoice"]),
        )
        .map(json),
    record_e_invoice_delivery: (args) => {
      const messageId = (args["message_id"] as string | undefined) ?? null;

      const existing = rows.find(
        (row) =>
          messageId !== null &&
          row["channel"] === args["channel"] &&
          row["messageId"] === messageId,
      );

      if (existing) {
        return { created: false, delivery: json(existing) };
      }

      const state =
        (args["state"] as string | undefined) ??
        (args["direction"] === "outbound"
          ? messageId === null
            ? "ready"
            : "queued"
          : absent(args["invoice"])
            ? "unmatched"
            : "received");

      const row: Row = {
        id: `d${rows.length + 1}`,
        organizationId: args["tenant"],
        invoiceId: args["invoice"] ?? null,
        direction: args["direction"],
        format: args["format"] ?? null,
        channel: args["channel"],
        messageId,
        state,
        reason: null,
        documentHash: args["document_hash"] ?? null,
        retentionRequired: messageId !== null,
      };

      rows.push(row);

      return { created: true, delivery: json(row) };
    },
    set_e_invoice_delivery_state: (args) => {
      const row = rows.find(
        (candidate) => candidate["id"] === args["delivery"],
      );

      if (!row) {
        throw new Error("E_INVOICE_DELIVERY_NOT_FOUND");
      }

      const from = row["state"] as State;
      const to = args["state"] as State;

      if (!E_INVOICE_DELIVERY_TRANSITIONS[from].includes(to)) {
        throw new Error(`E_INVOICE_DELIVERY_STATE ${from} -> ${to}`);
      }

      const messageId = row["messageId"] ?? args["message_id"] ?? null;

      if (messageId === null && to !== "rejected") {
        throw new Error("E_INVOICE_DELIVERY_INVALID");
      }

      Object.assign(row, {
        state: to,
        reason: args["reason"] ?? null,
        invoiceId: args["invoice"] ?? row["invoiceId"],
        messageId,
        retentionRequired:
          row["retentionRequired"] === true || messageId !== null,
      });

      return json(row);
    },
    record_e_invoice_response: (args) => {
      const row = rows.find(
        (candidate) => candidate["id"] === args["delivery"],
      );

      const code = args["response_code"] as InvoiceResponseCode;

      if (
        !row ||
        !canRecordEInvoiceResponse(
          {
            state: row["state"] as State,
            ...(absent(row["responseCode"])
              ? {}
              : { responseCode: row["responseCode"] as InvoiceResponseCode }),
          },
          code,
        )
      ) {
        throw new Error("the client asks only for a response it can record");
      }

      const ends = eInvoiceResponseState(code);

      Object.assign(row, {
        state:
          ends ??
          (row["direction"] === "outbound" ? "delivered" : row["state"]),
        responseCode: code,
        reason: args["reason"] ?? null,
      });

      return { changed: true, delivery: json(row) };
    },
    find_e_invoice_delivery: (args) =>
      rows.find(
        (row) =>
          row["channel"] === args["channel"] &&
          row["messageId"] === args["message_id"] &&
          (absent(args["tenant"]) || row["organizationId"] === args["tenant"]),
      ) ?? null,
    find_e_endpoint_party: (args) => {
      const id = `${String(args["scheme"])}:${String(args["endpoint_id"])}`;

      if (id === `${OUR.scheme}:${OUR.id}`) {
        return { organizationId: ORG, partyKind: "organization", partyId: ORG };
      }

      return id === `${SUPPLIER.scheme}:${SUPPLIER.id}`
        ? { organizationId: ORG, partyKind: "company", partyId: "c1" }
        : null;
    },
    create_invoice: (args) => {
      created.push(args);

      return BILL;
    },
  };

  return {
    rows,
    created,
    transport: {
      call(_schema: string, fn: string, args: Row) {
        const result = results[fn];

        if (!result) {
          return Promise.reject(new Error(`unexpected ${fn}`));
        }

        try {
          return Promise.resolve(result(args));
        } catch (cause) {
          return Promise.reject(cause);
        }
      },
    },
  };
}

const supplierXml = toUbl(
  {
    kind: "invoice",
    identifier: "S-1",
    buyerReference: "S-1",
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
  {
    seller: {
      name: "Paper BV",
      endpoint: SUPPLIER,
      address: { country: "NL" },
    },
    buyer: { name: "Us", endpoint: OUR, address: { country: "NL" } },
  },
).xml;

/** A faked eConnect PSB: token, lookup, send and download. */
function accessPoint() {
  const sent: FetchCall[] = [];

  const { fetch, calls } = fakeFetch((call) => {
    const url = new URL(call.url);

    if (url.pathname === "/connect/token") {
      return { body: { access_token: "token-1", expires_in: 3600 } };
    }

    expect(call.headers.get("authorization")).toBe("Bearer token-1");

    if (url.pathname === "/api/v1/peppol/deliveryOption") {
      return {
        body:
          url.searchParams.get("partyIds") === "0106:22222222"
            ? [{ partyId: "0106:22222222", protocol: "AS4" }]
            : [],
      };
    }

    if (url.pathname === "/api/v1/0106%3A11111111/salesInvoice/send") {
      sent.push(call);

      return {
        body: { documentId: call.headers.get("x-econnect-documentid") },
      };
    }

    if (
      url.pathname === "/api/v1/0106%3A11111111/purchaseInvoice/in-1/download"
    ) {
      return { text: supplierXml };
    }

    if (url.pathname === "/api/v1/0106%3A11111111/purchaseInvoice") {
      return { body: [{ documentId: "in-1" }] };
    }

    if (url.pathname.endsWith("/status")) {
      return { body: { status: "InvoiceSent" } };
    }

    if (url.pathname === "/api/v1/generic/validate") {
      return { body: { isValid: true, assertions: [] } };
    }

    if (url.pathname === "/api/v1/peppol/config/party/0106%3A11111111") {
      return { body: { partyId: "0106:11111111" } };
    }

    return { status: 404 };
  });

  return { fetch, calls, sent };
}

const format = {
  apiVersion: 1 as const,
  key: "fake",
  render: (invoice: { identifier?: string }) => ({
    type: "Invoice" as const,
    id: invoice.identifier ?? "",
    xml: `<Invoice><cbc:ID>${invoice.identifier ?? ""}</cbc:ID></Invoice>`,
  }),
};

// SAFETY: sendEInvoice reads only these fields.
const issued = {
  id: "i1",
  organizationId: ORG,
  identifier: "INV-1",
  status: "issued",
} as never;

async function hook(payload: Row, secret = SECRET): Promise<Request> {
  const body = JSON.stringify(payload);

  return new Request("https://app.example/api/e-invoices/webhook", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-econnect-signature": `sha256=${await hmacHex(secret, body)}`,
      "x-econnect-delivery": crypto.randomUUID(),
    },
    body,
  });
}

function setup() {
  const db = store();
  const ap = accessPoint();
  const invoices = createInvoices({ transport: db.transport });

  const channel: EInvoiceChannel = econnectChannel({
    clientId: "client",
    clientSecret: "secret",
    webhookSecret: SECRET,
    hosts: { psb: "https://psb.test", identity: "https://identity.test" },
    partyId: () => "0106:11111111",
    fetch: ap.fetch,
    now: () => NOW,
  });

  const handler = eInvoiceWebhook({
    channel,
    invoices,
    readUbl: (xml) => fromUbl(xml),
  });

  return { db, ap, invoices, channel, handler };
}

describe("an e-invoice through the eConnect adapter and its webhook", () => {
  it("is sent, queued, and delivered by the signed webhook", async () => {
    const { db, ap, invoices, channel, handler } = setup();

    const sent = await invoices.sendEInvoice({
      invoice: issued,
      format,
      channel,
    });

    expect(sent.ok && sent.data.delivery.state).toBe("queued");
    expect(ap.sent).toHaveLength(1);
    expect(ap.sent[0]?.headers.get("content-type")).toBe("application/xml");

    const messageId = sent.ok ? sent.data.delivery.messageId : undefined;

    expect(messageId).toBe(ap.sent[0]?.headers.get("x-econnect-documentid"));
    expect(db.rows[0]).toMatchObject({ retentionRequired: true });

    const retry = await handler(
      await hook({
        topic: "InvoiceSentRetry",
        documentId: messageId,
        partyId: "0106:11111111",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(retry.status).toBe(204);
    expect(db.rows[0]?.["state"]).toBe("pending");

    const delivered = await handler(
      await hook({
        topic: "InvoiceSent",
        documentId: messageId,
        partyId: "0106:11111111",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(delivered.status).toBe(204);
    expect(db.rows[0]?.["state"]).toBe("delivered");

    // A repeated or late webhook changes nothing.
    const late = await handler(
      await hook({
        topic: "InvoiceSentRetry",
        documentId: messageId,
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(late.status).toBe(204);
    expect(db.rows[0]?.["state"]).toBe("delivered");

    const approved = await handler(
      await hook({
        topic: "InvoiceResponseReceived",
        documentId: "response-1",
        refToDocumentId: messageId,
        details: { status: "AP" },
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(approved.status).toBe(204);
    expect(db.rows[0]).toMatchObject({ state: "approved", responseCode: "AP" });

    const answer = async (status: string) => {
      const response = await handler(
        await hook({
          topic: "InvoiceResponseReceived",
          documentId: `response-${status}`,
          refToDocumentId: messageId,
          details: { status },
          sentOn: new Date(NOW).toISOString(),
        }),
      );

      expect(response.status).toBe(204);

      return db.rows[0];
    };

    // A late "in process" changes nothing, and "paid" is kept.
    expect(await answer("IP")).toMatchObject({ responseCode: "AP" });
    expect(await answer("PD")).toMatchObject({
      state: "approved",
      responseCode: "PD",
    });
  });

  it("refuses a webhook with a bad signature or a stale timestamp", async () => {
    const { db, handler } = setup();

    const payload = {
      topic: "InvoiceSent",
      documentId: "m-1",
      sentOn: new Date(NOW).toISOString(),
    };

    expect((await handler(await hook(payload, "wrong"))).status).toBe(401);

    const stale = await handler(
      await hook({ ...payload, sentOn: new Date(NOW - 600_000).toISOString() }),
    );

    expect(stale.status).toBe(401);

    const unsigned = await handler(
      new Request("https://app.example/hook", {
        method: "POST",
        body: JSON.stringify(payload),
      }),
    );

    expect(unsigned.status).toBe(401);
    expect(db.rows).toHaveLength(0);
    expect(
      (await handler(new Request("https://app.example/hook"))).status,
    ).toBe(405);
  });

  it("answers 409 for a message the log doesn't know yet, so the access point retries", async () => {
    const { handler } = setup();

    const response = await handler(
      await hook({
        topic: "InvoiceSent",
        documentId: "unknown",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(response.status).toBe(409);
  });

  it("refuses a rejected send to deliver later and records the reason", async () => {
    const { db, invoices, channel, handler } = setup();

    const sent = await invoices.sendEInvoice({
      invoice: issued,
      format,
      channel,
    });

    const messageId = sent.ok ? sent.data.delivery.messageId : undefined;

    await handler(
      await hook({
        topic: "InvoiceSentError",
        documentId: messageId,
        message: "receiver AP refused the document",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(db.rows[0]).toMatchObject({
      state: "rejected",
      reason: "receiver AP refused the document",
    });

    const again = await invoices.sendEInvoice({
      invoice: issued,
      format,
      channel,
    });

    expect(again.ok).toBe(true);
    expect(db.rows).toHaveLength(2);
  });

  it("takes an inbound document announced by a webhook into a purchase bill", async () => {
    const { db, handler } = setup();

    const response = await handler(
      await hook({
        topic: "InvoiceReceived",
        documentId: "in-1",
        partyId: "0106:11111111",
        createdBy: "peppol",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(response.status).toBe(204);
    expect(db.created).toHaveLength(1);
    expect(db.created[0]?.["attrs"]).toMatchObject({
      direction: "purchase",
      supplierReference: "S-1",
      company: { type: "company", id: "c1" },
    });
    expect(db.rows[0]).toMatchObject({
      direction: "inbound",
      messageId: "in-1",
      state: "received",
      invoiceId: "b1",
      retentionRequired: true,
    });

    // The access point delivers at least once: a replay adds nothing.
    await handler(
      await hook({
        topic: "InvoiceReceived",
        documentId: "in-1",
        partyId: "0106:11111111",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(db.created).toHaveLength(1);
  });

  it("acknowledges a received document for a participant id nobody has", async () => {
    const { db, handler } = setup();

    const response = await handler(
      await hook({
        topic: "InvoiceReceived",
        documentId: "in-2",
        partyId: "0106:99999999",
        sentOn: new Date(NOW).toISOString(),
      }),
    );

    expect(response.status).toBe(204);
    expect(db.rows).toHaveLength(0);
  });
});

describe("receiveEInvoices over the eConnect adapter", () => {
  it("lists and downloads what waits at the access point", async () => {
    const db = store();

    const { fetch } = fakeFetch((call) => {
      const url = new URL(call.url);

      if (url.pathname === "/connect/token") {
        return { body: { access_token: "t" } };
      }

      if (url.pathname === "/api/v1/0106%3A11111111/purchaseInvoice") {
        return { body: [{ documentId: "in-1" }] };
      }

      return url.pathname.endsWith("/purchaseInvoice/in-1/download")
        ? { text: supplierXml }
        : { status: 404 };
    });

    const invoices = createInvoices({ transport: db.transport });

    const result = await invoices.receiveEInvoices({
      organizationId: ORG,
      channel: econnectChannel({
        clientId: "c",
        clientSecret: "s",
        hosts: { psb: "https://psb.test", identity: "https://id.test" },
        partyId: () => "0106:11111111",
        fetch,
      }),
      readUbl: (xml) => fromUbl(xml),
    });

    expect(result.ok && result.data.created).toHaveLength(1);
    expect(result.ok && result.data.created[0]?.state).toBe("received");
  });
});

describe("the eConnect adapter against the faked access point", () => {
  it("passes the EInvoiceChannel conformance kit", async () => {
    const { channel } = setup();

    const report = await testEInvoiceChannel(channel, {
      organizationId: ORG,
      document: { type: "Invoice", id: "INV-1", xml: "<Invoice/>" },
      invoice: issued,
      recipient: BUYER,
      unknownRecipient: { scheme: "0106", id: "00000000" },
      registered: OUR,
    });

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });
});
