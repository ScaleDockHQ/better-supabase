import { describe, expect, it } from "vitest";

import type { FetchAnswer, FetchCall } from "../../cli/fixtures/fake-fetch.ts";

import { hmacHex } from "../../../src/core/hmac.ts";
import {
  ECONNECT_HOSTS,
  econnectChannel,
  econnectValidation,
  econnectWebhookEvents,
  endpointOfParticipant,
  participantId,
  ublDocumentOf,
  verifyEconnectWebhook,
} from "../../../src/e-invoicing/econnect/index.ts";
import { fakeFetch } from "../../cli/fixtures/fake-fetch.ts";

const HOSTS = { psb: "https://psb.test", identity: "https://id.test" };
const ENDPOINT = { scheme: "0106", id: "12345678" };
const CONTEXT = { organizationId: "o" };
const DOCUMENT = { type: "Invoice" as const, id: "INV-1", xml: "<Invoice/>" };

function channel(
  respond: (call: FetchCall) => FetchAnswer,
  extra: { now?: () => number; partyId?: () => string } = {},
) {
  const fake = fakeFetch((call) =>
    new URL(call.url).pathname === "/connect/token"
      ? { body: { access_token: "t", expires_in: 120 } }
      : respond(call),
  );

  return {
    ...fake,
    channel: econnectChannel({
      clientId: "c",
      clientSecret: "s",
      hosts: HOSTS,
      fetch: fake.fetch,
      partyId: extra.partyId ?? (() => "0106:1"),
      ...(extra.now ? { now: extra.now } : {}),
    }),
  };
}

describe("participant ids", () => {
  it("writes and reads scheme:id", () => {
    expect(participantId(ENDPOINT)).toBe("0106:12345678");
    expect(endpointOfParticipant("0106:12345678")).toEqual(ENDPOINT);
    expect(
      endpointOfParticipant("iso6523-actorid-upis::0190:00000001"),
    ).toEqual({ scheme: "0190", id: "00000001" });
    expect(endpointOfParticipant("NL:KVK:1")).toBeUndefined();
    expect(endpointOfParticipant(42)).toBeUndefined();
  });

  it("reads the root and number of a UBL document", () => {
    expect(
      ublDocumentOf(
        '<?xml version="1.0"?><CreditNote xmlns="x"><cbc:ID>CN-1</cbc:ID></CreditNote>',
      ),
    ).toEqual({ type: "CreditNote", id: "CN-1" });
    expect(ublDocumentOf("<Invoice><ID>I-9</ID></Invoice>")).toEqual({
      type: "Invoice",
      id: "I-9",
    });
    expect(ublDocumentOf("<ID ".repeat(50_000))).toEqual({
      type: "Invoice",
      id: "",
    });
    expect(ublDocumentOf("nothing")).toEqual({ type: "Invoice", id: "" });
  });
});

describe("econnectChannel", () => {
  it("defaults to the acceptance sandbox", async () => {
    const { fetch, calls } = fakeFetch(() => ({ status: 500 }));

    const ap = econnectChannel({
      clientId: "c",
      clientSecret: "s",
      fetch,
      partyId: () => "0106:1",
    });

    await expect(
      ap.send(DOCUMENT, {
        ...CONTEXT,
        recipient: ENDPOINT,
        invoice: {} as never,
      }),
    ).rejects.toThrow("identity server refused");
    expect(calls[0]?.url).toBe(
      `${ECONNECT_HOSTS.acceptance.identity}/connect/token`,
    );
    expect(calls[0]?.body).toContain("grant_type=client_credentials");
    expect(calls[0]?.body).toContain("scope=ap");
  });

  it("sends an ordering document to the receiver the app names", async () => {
    const order = { type: "Order" as const, id: "PO-1", xml: "<Order/>" };

    const context = {
      ...CONTEXT,
      sender: { scheme: "0106", id: "87654321" },
      recipient: ENDPOINT,
    };

    const { channel: ap, calls } = channel(() => ({
      body: { documentId: "d-1" },
    }));

    expect(await ap.sendDocument?.(order, context)).toEqual({
      messageId: "d-1",
      state: "queued",
    });

    const call = calls.at(-1);

    expect(call?.url).toBe(
      "https://psb.test/api/v1/0106%3A1/generic/send?receiverId=0106%3A12345678",
    );
    expect(call?.body).toBe("<Order/>");

    const { channel: refusing } = channel(() => ({ status: 400 }));

    await expect(refusing.sendDocument?.(order, context)).rejects.toThrow(
      "sending the Order",
    );
  });

  it("sends from the sender's own participant id without a partyId", async () => {
    const fake = fakeFetch((call) => ({
      body: call.url.endsWith("/connect/token")
        ? { access_token: "t", expires_in: 120 }
        : { documentId: "d-1" },
    }));

    await econnectChannel({
      clientId: "c",
      clientSecret: "s",
      hosts: HOSTS,
      fetch: fake.fetch,
    }).sendDocument?.(
      { type: "Order", id: "PO-1", xml: "<Order/>" },
      {
        ...CONTEXT,
        sender: { scheme: "0106", id: "87654321" },
        recipient: ENDPOINT,
      },
    );

    expect(fake.calls.at(-1)?.url).toContain("/api/v1/0106%3A87654321/");
  });

  it("reuses the token until it expires", async () => {
    let now = 0;

    const { channel: ap, calls } = channel(() => ({ body: [{ x: 1 }] }), {
      now: () => now,
    });

    await ap.lookup?.(ENDPOINT, CONTEXT);
    await ap.lookup?.(ENDPOINT, CONTEXT);
    now = 120_000;
    await ap.lookup?.(ENDPOINT, CONTEXT);

    expect(
      calls.filter((call) => call.url.endsWith("/connect/token")),
    ).toHaveLength(2);
  });

  it("sends with an idempotency id and takes the id the PSB answers", async () => {
    const { channel: ap, calls } = channel((call) =>
      call.url.endsWith("/salesInvoice/send")
        ? { body: { documentId: "psb-1" } }
        : { status: 404 },
    );

    const sent = await ap.send(DOCUMENT, {
      ...CONTEXT,
      recipient: ENDPOINT,
      invoice: {} as never,
    });

    expect(sent).toEqual({ messageId: "psb-1", state: "queued" });

    const call = calls.find((c) => c.url.endsWith("/send"));

    expect(call?.url).toBe(
      "https://psb.test/api/v1/0106%3A1/salesInvoice/send",
    );
    expect(call?.body).toBe("<Invoice/>");
    expect(call?.headers.get("x-econnect-documentid")).toMatch(
      /^[0-9a-f-]{36}$/,
    );
  });

  it("falls back to its own document id, or a plain-text id", async () => {
    const plain = channel(() => ({ text: "psb-2" }));

    expect(
      (
        await plain.channel.send(DOCUMENT, {
          ...CONTEXT,
          recipient: ENDPOINT,
          invoice: {} as never,
        })
      ).messageId,
    ).toBe("psb-2");

    const empty = channel(() => ({ text: "" }));

    const sent = await empty.channel.send(DOCUMENT, {
      ...CONTEXT,
      recipient: ENDPOINT,
      invoice: {} as never,
    });

    expect(sent.messageId).toBe(
      empty.calls.at(-1)?.headers.get("x-econnect-documentid"),
    );
  });

  it("uses the seller endpoint as the party, or asks for partyId", async () => {
    const { fetch, calls } = fakeFetch((call) =>
      call.url.endsWith("/connect/token")
        ? { body: { access_token: "t" } }
        : { body: { documentId: "x" } },
    );

    const ap = econnectChannel({
      clientId: "c",
      clientSecret: "s",
      hosts: HOSTS,
      fetch,
    });

    await ap.send(DOCUMENT, {
      ...CONTEXT,
      endpoints: { seller: { scheme: "0190", id: "9" } },
      recipient: ENDPOINT,
      invoice: {} as never,
    });

    expect(calls.at(-1)?.url).toContain("/api/v1/0190%3A9/salesInvoice/send");
    await expect(ap.status?.("x", CONTEXT)).rejects.toThrow("options.partyId");
  });

  it("answers a received document with a code, reasons and actions", async () => {
    const { channel: ap, calls } = channel(() => ({ body: "ok" }));

    await ap.respond?.(
      {
        code: "RE",
        reasons: [{ code: "REF", text: "Wrong order" }, { code: "PRI" }],
        actions: [{ code: "NIN" }],
        note: "Call us",
      },
      { ...CONTEXT, messageId: "doc 1" },
    );
    await ap.respond?.({ code: "AP" }, { ...CONTEXT, messageId: "doc-2" });

    expect(calls[1]?.url).toBe(
      `${HOSTS.psb}/api/v1/0106%3A1/purchaseInvoice/doc%201/response`,
    );
    expect(calls[1]?.method).toBe("POST");
    expect(JSON.parse(calls[1]?.body ?? "")).toEqual({
      status: "RE",
      reasons: { REF: "Wrong order", PRI: "" },
      actions: { NIN: "" },
      note: "Call us",
    });
    expect(JSON.parse(calls[2]?.body ?? "")).toEqual({
      status: "AP",
      reasons: {},
      actions: {},
    });

    const refused = channel(() => ({ status: 404, body: "no document" }));

    // A repeated id is an answer eConnect already has.
    const repeated = channel(() => ({ status: 409, body: "duplicate" }));

    await repeated.channel.respond?.(
      { code: "AP" },
      { ...CONTEXT, messageId: "doc-1", responseId: "r-1" },
    );

    expect(repeated.calls.at(-1)?.headers.get("x-econnect-documentid")).toBe(
      "r-1",
    );
    await expect(
      repeated.channel.respond?.(
        { code: "AP" },
        { ...CONTEXT, messageId: "doc-1" },
      ),
    ).rejects.toThrow("HTTP 409");

    await expect(
      refused.channel.respond?.(
        { code: "AP" },
        { ...CONTEXT, messageId: "gone" },
      ),
    ).rejects.toThrow("responding to gone failed with HTTP 404");
  });

  it("names the HTTP status when the PSB refuses", async () => {
    const { channel: ap } = channel(() => ({ status: 400, text: "bad xml" }));

    await expect(
      ap.send(DOCUMENT, {
        ...CONTEXT,
        recipient: ENDPOINT,
        invoice: {} as never,
      }),
    ).rejects.toThrow("HTTP 400: bad xml");
    await expect(ap.status?.("m", CONTEXT)).rejects.toThrow("HTTP 400");
    await expect(ap.receive?.(CONTEXT)).rejects.toThrow("HTTP 400");
    await expect(ap.lookup?.(ENDPOINT, CONTEXT)).rejects.toThrow("HTTP 400");
    await expect(ap.validate?.(DOCUMENT, CONTEXT)).rejects.toThrow("HTTP 400");
    await expect(
      ap.receive?.({ ...CONTEXT, messageIds: ["m"] }),
    ).rejects.toThrow("downloading m");
  });

  it.each([
    [{ status: "Sent" }, { state: "delivered" }],
    [
      { state: "InvoiceSentError", message: "no AP" },
      { state: "rejected", reason: "no AP" },
    ],
    [{ topic: "InvoiceSentRetry" }, { state: "pending" }],
    ["Delivered", { state: "delivered" }],
    [{}, { state: "pending" }],
  ])("maps the status %j", async (answer, expected) => {
    const { channel: ap, calls } = channel(() =>
      typeof answer === "string" ? { text: answer } : { body: answer },
    );

    expect(await ap.status?.("m 1", CONTEXT)).toEqual(expected);
    expect(calls.at(-1)?.url).toBe(
      "https://psb.test/api/v1/0106%3A1/salesInvoice/m%201/status",
    );
  });

  it("looks the buyer up in the Peppol delivery options", async () => {
    const answers: FetchAnswer[] = [
      { body: [{ partyId: "0106:12345678" }] },
      { body: [] },
      { status: 404 },
      { status: 204 },
      { body: { partyId: "0106:12345678" } },
    ];

    const { channel: ap, calls } = channel(() => answers.shift() ?? {});
    const results: (boolean | undefined)[] = [];

    for (let index = 0; index < 5; index += 1) {
      results.push(await ap.lookup?.(ENDPOINT, CONTEXT));
    }

    expect(results).toEqual([true, false, false, false, true]);

    const url = new URL(calls.at(-1)?.url ?? "");

    expect(url.pathname).toBe("/api/v1/peppol/deliveryOption");
    expect(url.searchParams.get("partyIds")).toBe("0106:12345678");
    expect(url.searchParams.get("documentFamily")).toBe("Invoice");
  });

  it("lists received documents in either shape and skips ids it can't read", async () => {
    const lists: FetchAnswer[] = [
      { body: { items: [{ id: "a" }, 7] } },
      { body: ["b"] },
      { body: { unexpected: true } },
    ];

    const { channel: ap } = channel((call) =>
      call.url.endsWith("/download")
        ? { text: "<Invoice><cbc:ID>X</cbc:ID></Invoice>" }
        : (lists.shift() ?? {}),
    );

    expect((await ap.receive?.(CONTEXT))?.map((doc) => doc.messageId)).toEqual([
      "a",
    ]);
    expect((await ap.receive?.(CONTEXT))?.map((doc) => doc.messageId)).toEqual([
      "b",
    ]);
    expect(await ap.receive?.(CONTEXT)).toEqual([]);
  });

  it("validates with the PSB and maps its assertions", async () => {
    const { channel: ap, calls } = channel(() => ({
      body: {
        isValid: false,
        assertions: [
          { artifact: "schema", flag: "success", text: "ok" },
          {
            artifact: "business-rules",
            flag: "error",
            text: "[BR-CO-10]-Sum of Invoice line net amount = Σ Invoice line net amount.",
          },
          { artifact: "business-rules", flag: "warning", text: "Note" },
          "junk",
        ],
      },
    }));

    const result = await ap.validate?.(DOCUMENT, CONTEXT);

    expect(result).toEqual({
      valid: false,
      validator: "econnect",
      assertions: [
        {
          rule: "BR-CO-10",
          flag: "fatal",
          message:
            "[BR-CO-10]-Sum of Invoice line net amount = Σ Invoice line net amount.",
          source: "access-point",
        },
        {
          rule: "business-rules",
          flag: "warning",
          message: "Note",
          source: "access-point",
        },
      ],
    });
    expect(calls.at(-1)?.url).toBe("https://psb.test/api/v1/generic/validate");
    expect(econnectValidation({ isValid: true }).valid).toBe(true);
    expect(econnectValidation("nope").valid).toBe(false);
  });

  it("registers a receiver at the SMP and reads the registration", async () => {
    const answers: FetchAnswer[] = [
      { status: 200, text: "" },
      { status: 422, text: "KVK number unknown" },
      { status: 409 },
      { status: 503 },
      { status: 404 },
      { body: { partyId: "0106:12345678" } },
      { status: 500 },
    ];

    const { channel: ap, calls } = channel(() => answers.shift() ?? {});
    const role = { ...CONTEXT, role: "receiver" as const };

    expect(
      await ap.register?.(ENDPOINT, { ...role, name: "Acme", country: "NL" }),
    ).toEqual({ state: "receiver" });

    const put = calls.at(-1);

    expect(put?.method).toBe("PUT");
    expect(put?.url).toBe(
      "https://psb.test/api/v1/peppol/config/party/0106%3A12345678",
    );
    expect(JSON.parse(put?.body ?? "{}")).toMatchObject({
      businessCard: { names: { value: "Acme" }, countryCode: { value: "NL" } },
      capabilities: { invoices: { state: "on" } },
    });

    expect(await ap.register?.(ENDPOINT, role)).toEqual({
      state: "rejected",
      reason: "KVK number unknown",
    });
    expect(await ap.register?.(ENDPOINT, role)).toEqual({
      state: "rejected",
      reason: "HTTP 409",
    });
    await expect(ap.register?.(ENDPOINT, role)).rejects.toThrow("HTTP 503");
    expect(await ap.registration?.(ENDPOINT, CONTEXT)).toEqual({
      state: "not_registered",
    });
    expect(await ap.registration?.(ENDPOINT, CONTEXT)).toEqual({
      state: "receiver",
    });
    await expect(ap.registration?.(ENDPOINT, CONTEXT)).rejects.toThrow(
      "HTTP 500",
    );
  });

  it("registers a sender without the SMP", async () => {
    const { channel: ap, calls } = channel(() => ({ status: 500 }));

    expect(
      await ap.register?.(ENDPOINT, { ...CONTEXT, role: "sender" }),
    ).toEqual({ state: "sender" });
    expect(calls).toHaveLength(0);
  });

  it("refuses every webhook without a secret", async () => {
    const { channel: ap } = channel(() => ({}));

    const result = await ap.webhook?.({
      headers: new Headers({ "x-econnect-signature": "sha256=00" }),
      body: "{}",
    });

    expect(result?.ok ? undefined : result?.error.code).toBe(
      "WEBHOOK_SIGNATURE_MISSING",
    );
  });
});

describe("verifyEconnectWebhook", () => {
  const now = Date.parse("2026-12-09T10:00:00Z");

  const body = JSON.stringify({
    topic: "InvoiceSent",
    sentOn: "2026-12-09T09:58:00Z",
  });

  const signed = async (secret: string, text = body) => ({
    headers: new Headers({
      "x-econnect-signature": `sha256=${await hmacHex(secret, text)}`,
    }),
    body: text,
  });

  it("accepts any of the rotating secrets", async () => {
    const result = await verifyEconnectWebhook(
      await signed("new"),
      ["old", "new"],
      { now: () => now },
    );

    expect(result.ok && result.data).toMatchObject({ topic: "InvoiceSent" });
  });

  it("refuses a body that is not JSON, or has no sentOn", async () => {
    const notJson = await verifyEconnectWebhook(
      await signed("s", "nope"),
      "s",
      { now: () => now },
    );

    expect(notJson.ok ? undefined : notJson.error.status).toBe(400);

    const noTime = await verifyEconnectWebhook(
      await signed("s", JSON.stringify({ topic: "x" })),
      "s",
      { now: () => now },
    );

    expect(noTime.ok ? undefined : noTime.error.code).toBe("WEBHOOK_TIMESTAMP");

    const late = await verifyEconnectWebhook(await signed("s"), "s", {
      now: () => now + 3_600_000,
      tolerance: 60,
    });

    expect(late.ok).toBe(false);
  });
});

describe("econnectWebhookEvents", () => {
  it.each([
    [
      { topic: "InvoiceSent", documentId: "m" },
      [{ kind: "status", messageId: "m", state: "delivered" }],
    ],
    [
      { topic: "InvoiceSentError", documentId: "m" },
      [{ kind: "status", messageId: "m", state: "rejected" }],
    ],
    [
      {
        topic: "MessageLevelStatusReceived",
        documentId: "mls",
        refToDocumentId: "m",
        details: { responseCode: "ab" },
      },
      [{ kind: "ignored", topic: "MessageLevelStatusReceived" }],
    ],
    [
      {
        topic: "MessageLevelStatusReceived",
        documentId: "mls",
        refToDocumentId: "m",
        details: { statusCode: "AP" },
      },
      [{ kind: "status", messageId: "m", state: "delivered" }],
    ],
    [
      {
        topic: "InvoiceResponseReceived",
        documentId: "r",
        refToDocumentId: "m",
        details: { status: "RE" },
        message: "wrong PO",
      },
      [
        {
          kind: "status",
          messageId: "m",
          state: "rejected",
          reason: "wrong PO",
          responseCode: "RE",
        },
      ],
    ],
    [
      {
        topic: "InvoiceResponseReceived",
        documentId: "r",
        refToDocumentId: "m",
        details: { status: "UQ" },
        message: "which project?",
      },
      [
        {
          kind: "status",
          messageId: "m",
          state: "delivered",
          reason: "which project?",
          responseCode: "UQ",
        },
      ],
    ],
    [
      { topic: "InvoiceResponseReceived", documentId: "r", details: "none" },
      [{ kind: "ignored", topic: "InvoiceResponseReceived" }],
    ],
    [
      { topic: "InvoiceReceived", documentId: "in", partyId: "bad" },
      [{ kind: "received", messageId: "in" }],
    ],
    [
      { topic: "OrderReceived", documentId: "o" },
      [{ kind: "ignored", topic: "OrderReceived" }],
    ],
    [{ topic: "InvoiceSent" }, [{ kind: "ignored", topic: "InvoiceSent" }]],
    [{}, [{ kind: "ignored", topic: "unknown" }]],
    ["nope", []],
  ])("reads %j", (payload, events) => {
    expect(econnectWebhookEvents(payload)).toEqual(events);
  });
});
