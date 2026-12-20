import { describe, expect, it, vi } from "vitest";

import type {
  EInvoiceChannel,
  EInvoiceWebhookEvent,
} from "../../src/e-invoicing/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { eInvoiceWebhook } from "../../src/e-invoicing/index.ts";

const ENDPOINT = { scheme: "0106", id: "22222222" };
const failure = (error: ReturnType<typeof dbError>) => ({ ok: false, error });
const done = { ok: true, data: undefined };

/** A channel whose webhook reports the given events, over a mocked writer. */
function setup(events: readonly EInvoiceWebhookEvent[], party?: unknown) {
  const channel = {
    apiVersion: 1,
    key: "fake",
    send: vi.fn(),
    webhook: () => Promise.resolve({ ok: true, data: events }),
  } as unknown as EInvoiceChannel;

  const invoices = {
    applyEInvoiceStatus: vi.fn(() => Promise.resolve(done)),
    findEInvoiceParty: vi.fn(() => Promise.resolve({ ok: true, data: party })),
    receiveEInvoices: vi.fn(() => Promise.resolve(done)),
    setEInvoiceRegistration: vi.fn(() => Promise.resolve(done)),
  };

  const readUbl = vi.fn();

  const handler = eInvoiceWebhook({
    channel,
    // SAFETY: the mock covers the methods the handler calls.
    invoices: invoices as never,
    readUbl,
  });

  const call = () =>
    handler(
      new Request("https://app.example/hook", { method: "POST", body: "{}" }),
    );

  return { channel, invoices, readUbl, handler, call };
}

const status: EInvoiceWebhookEvent = {
  kind: "status",
  messageId: "m1",
  state: "rejected",
  reason: "no",
};

const received: EInvoiceWebhookEvent = {
  kind: "received",
  messageId: "m2",
  receiver: ENDPOINT,
};

const registration: EInvoiceWebhookEvent = {
  kind: "registration",
  participant: ENDPOINT,
  registration: { state: "receiver" },
};

const person = { organizationId: "o", partyKind: "customer", partyId: "p1" };

describe("eInvoiceWebhook events", () => {
  it("refuses a channel without webhooks", () => {
    expect(() =>
      eInvoiceWebhook({
        channel: { apiVersion: 1, key: "plain", send: vi.fn() },
        invoices: {} as never,
      }),
    ).toThrow('e-invoice channel "plain" has no webhooks');
  });

  it("answers 413 when the body is over the limit", async () => {
    const { channel, invoices } = setup([]);

    const handler = eInvoiceWebhook({
      channel,
      invoices: invoices as never,
      maxBodyBytes: 4,
    });

    const response = await handler(
      new Request("https://app.example/hook", {
        method: "POST",
        body: "too long a body",
      }),
    );

    expect(response.status).toBe(413);
    expect(await response.text()).toContain("WEBHOOK_TOO_LARGE");
  });

  it("passes the reason of a status and omits it when there is none", async () => {
    const { invoices, call } = setup([
      status,
      { kind: "status", messageId: "m3", state: "delivered" },
      { kind: "ignored", topic: "retry" },
    ]);

    expect((await call()).status).toBe(204);
    expect(invoices.applyEInvoiceStatus.mock.calls).toEqual([
      [{ channel: "fake", messageId: "m1", state: "rejected", reason: "no" }],
      [{ channel: "fake", messageId: "m3", state: "delivered" }],
    ]);
  });

  it.each([
    ["E_INVOICE_DELIVERY_NOT_FOUND", 409],
    ["OTHER", 504],
  ])("maps a status failure hinted %s to %i", async (hint, code) => {
    const { invoices, call } = setup([status]);

    invoices.applyEInvoiceStatus.mockResolvedValueOnce(
      failure(dbError("timeout", "boom", { hint })) as never,
    );

    expect((await call()).status).toBe(code);
  });

  it("skips a received document without a reader, a receiver or a party", async () => {
    const noReceiver = setup([{ kind: "received", messageId: "m2" }], person);

    await noReceiver.call();

    expect(noReceiver.invoices.findEInvoiceParty).not.toHaveBeenCalled();

    const unknown = setup([received], undefined);

    expect((await unknown.call()).status).toBe(204);
    expect(unknown.invoices.receiveEInvoices).not.toHaveBeenCalled();

    unknown.invoices.findEInvoiceParty.mockClear();

    const noReader = eInvoiceWebhook({
      channel: unknown.channel,
      invoices: unknown.invoices as never,
    });

    expect(
      (await noReader(new Request("https://a.test/", { method: "POST" })))
        .status,
    ).toBe(204);
    expect(unknown.invoices.findEInvoiceParty).not.toHaveBeenCalled();
  });

  it("fetches a received document for the organization behind the endpoint", async () => {
    const { invoices, readUbl, call } = setup([received], person);

    expect((await call()).status).toBe(204);
    expect(invoices.findEInvoiceParty).toHaveBeenCalledWith({
      endpoint: ENDPOINT,
    });
    expect(invoices.receiveEInvoices).toHaveBeenCalledWith(
      expect.objectContaining({
        organizationId: "o",
        readUbl,
        messageIds: ["m2"],
      }),
    );
  });

  it("answers the error of a failed lookup or receive", async () => {
    const lookup = setup([received], person);

    lookup.invoices.findEInvoiceParty.mockResolvedValueOnce(
      failure(dbError("network", "down")) as never,
    );

    expect((await lookup.call()).status).toBe(503);

    const receive = setup([received], person);

    receive.invoices.receiveEInvoices.mockResolvedValueOnce(
      failure(dbError("network", "down")) as never,
    );

    expect((await receive.call()).status).toBe(503);
  });

  it("records a registration change for a person's party only", async () => {
    const { invoices, call } = setup(
      [
        registration,
        {
          ...registration,
          registration: { state: "rejected", reason: "bad id" },
        },
      ],
      person,
    );

    expect((await call()).status).toBe(204);
    expect(invoices.setEInvoiceRegistration.mock.calls).toEqual([
      [
        {
          organizationId: "o",
          partyKind: "customer",
          partyId: "p1",
          channel: "fake",
          registration: "receiver",
        },
      ],
      [
        {
          organizationId: "o",
          partyKind: "customer",
          partyId: "p1",
          channel: "fake",
          registration: "rejected",
          reason: "bad id",
        },
      ],
    ]);

    for (const found of [undefined, { ...person, partyKind: "company" }]) {
      const skipped = setup([registration], found);

      expect((await skipped.call()).status).toBe(204);
      expect(skipped.invoices.setEInvoiceRegistration).not.toHaveBeenCalled();
    }
  });

  it("answers the error of a failed registration lookup or write", async () => {
    const lookup = setup([registration], person);

    lookup.invoices.findEInvoiceParty.mockResolvedValueOnce(
      failure(dbError("network", "down")) as never,
    );

    expect((await lookup.call()).status).toBe(503);

    const write = setup([registration], person);

    write.invoices.setEInvoiceRegistration.mockResolvedValueOnce(
      failure(dbError("network", "down")) as never,
    );

    expect((await write.call()).status).toBe(503);
  });
});
