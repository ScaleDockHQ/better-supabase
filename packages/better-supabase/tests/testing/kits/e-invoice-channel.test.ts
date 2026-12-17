import { describe, expect, it } from "vitest";

import type { EInvoiceChannel } from "../../../src/e-invoicing/index.ts";

import { err, ok } from "../../../src/core/result.ts";
import { ConformanceError } from "../../../src/testing/conformance.ts";
import {
  testEInvoiceChannel,
  testEInvoiceValidator,
} from "../../../src/testing/index.ts";

const recipient = { scheme: "0106", id: "12345678" };
const unknownRecipient = { scheme: "0106", id: "00000000" };

const options = {
  organizationId: "o",
  document: { type: "Invoice" as const, id: "INV-1", xml: "<Invoice/>" },
  // SAFETY: the kit hands the invoice to the channel without reading it.
  invoice: { id: "i1" } as never,
  recipient,
  unknownRecipient,
};

function fullChannel(over: Partial<EInvoiceChannel> = {}): EInvoiceChannel {
  return {
    apiVersion: 1,
    key: "memory",
    send: () => Promise.resolve({ messageId: "m-1" }),
    lookup: (participant) => Promise.resolve(participant.id === recipient.id),
    status: () => Promise.resolve({ state: "delivered" }),
    receive: () =>
      Promise.resolve([
        { type: "Invoice", id: "B-1", xml: "<Invoice/>", messageId: "in-1" },
      ]),
    ...over,
  };
}

async function failures(channel: EInvoiceChannel): Promise<string[]> {
  const error = await testEInvoiceChannel(channel, options).then(
    () => undefined,
    (cause: unknown) => cause,
  );

  expect(error).toBeInstanceOf(ConformanceError);

  return (error as ConformanceError).report.checks
    .filter((check) => !check.ok)
    .map((check) => check.name);
}

describe("testEInvoiceChannel", () => {
  it("passes a channel with every optional method", async () => {
    let sends = 0;

    const report = await testEInvoiceChannel(
      fullChannel({
        send: () => {
          sends += 1;

          return Promise.resolve({ messageId: "m-1" });
        },
      }),
      options,
    );

    expect(report.subject).toBe('EInvoiceChannel "memory"');
    expect(report.checks.every((check) => check.ok)).toBe(true);
    expect(sends).toBe(1);
  });

  it("sends the ordering document the test gives, and reports a missing id", async () => {
    const sent: string[] = [];

    const tradeDocument = {
      document: { type: "Order" as const, id: "PO-1", xml: "<Order/>" },
      sender: unknownRecipient,
    };

    const channel = fullChannel({
      sendDocument: (document, context) => {
        sent.push(
          `${document.id} ${context.sender.id} ${context.recipient.id}`,
        );

        return Promise.resolve({ messageId: "m-2" });
      },
    });

    await testEInvoiceChannel(channel, options);
    await testEInvoiceChannel(channel, { ...options, tradeDocument });

    expect(sent).toEqual(["PO-1 00000000 12345678"]);

    await expect(
      testEInvoiceChannel(
        fullChannel({ sendDocument: () => Promise.resolve({ messageId: "" }) }),
        { ...options, tradeDocument },
      ),
    ).rejects.toBeInstanceOf(ConformanceError);
  });

  it("answers the received document the test names, and reports a failure", async () => {
    const answered: string[] = [];

    const channel = fullChannel({
      respond: (answer, { messageId }) => {
        answered.push(`${messageId} ${answer.code}`);

        return messageId === "in-1"
          ? Promise.resolve()
          : Promise.reject(new Error("unknown document"));
      },
    });

    await testEInvoiceChannel(channel, options);
    await testEInvoiceChannel(channel, { ...options, answerable: "in-1" });

    await expect(
      testEInvoiceChannel(channel, { ...options, answerable: "in-2" }),
    ).rejects.toBeInstanceOf(ConformanceError);
    expect(answered).toEqual(["in-1 IP", "in-2 IP"]);
  });

  it("passes a send-only channel", async () => {
    const { unknownRecipient: _unknown, ...sendOnly } = options;

    const report = await testEInvoiceChannel(
      {
        apiVersion: 1,
        key: "send-only",
        send: () => Promise.resolve({ messageId: "m-1" }),
      },
      sendOnly,
    );

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });

  it("fails a lookup that finds everyone", async () => {
    expect(
      await failures(fullChannel({ lookup: () => Promise.resolve(true) })),
    ).toEqual(["finds a participant on the network, and not an unknown one"]);
  });

  it("fails a rejected status without a reason and an unknown state", async () => {
    expect(
      await failures(
        fullChannel({ status: () => Promise.resolve({ state: "rejected" }) }),
      ),
    ).toEqual([
      "reports a state for a sent message, with a reason when rejected",
    ]);
    expect(
      await failures(
        // SAFETY: simulates a channel that reports a state outside the union.
        fullChannel({
          status: () => Promise.resolve({ state: "lost" } as never),
        }),
      ),
    ).toEqual([
      "reports a state for a sent message, with a reason when rejected",
    ]);
  });

  it("fails a received document without an id or XML", async () => {
    expect(
      await failures(
        fullChannel({
          receive: () =>
            Promise.resolve([
              { type: "Invoice", id: "B-1", xml: "", messageId: "in-1" },
            ]),
        }),
      ),
    ).toEqual(["receives documents that carry a message id and XML"]);
  });

  it("fails another apiVersion and an empty message id", async () => {
    expect(
      await failures(
        // SAFETY: simulates a channel built for a newer API.
        fullChannel({
          apiVersion: 2 as never,
          send: () => Promise.resolve({ messageId: "" }),
        }),
      ),
    ).toEqual([
      "has apiVersion 1 and a key",
      "sends a document and returns a message id",
    ]);
  });
});

describe("testEInvoiceChannel on the newer optional methods", () => {
  it("passes validation, registration and a webhook that refuses", async () => {
    const report = await testEInvoiceChannel(
      fullChannel({
        validate: () =>
          Promise.resolve({ valid: true, assertions: [], validator: "m" }),
        registration: () => Promise.resolve({ state: "receiver" }),
        webhook: () =>
          Promise.resolve(
            err({ kind: "unauthorized", message: "no signature", status: 401 }),
          ),
      }),
      { ...options, registered: recipient },
    );

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });

  it("fails a refused document, an unknown registration and an open webhook", async () => {
    const error = await testEInvoiceChannel(
      fullChannel({
        validate: () =>
          Promise.resolve({
            valid: false,
            validator: "m",
            assertions: [
              {
                rule: "BR-01",
                flag: "fatal",
                message: "x",
                source: "access-point",
              },
            ],
          }),
        // SAFETY: a channel that reports a state outside the contract.
        registration: () => Promise.resolve({ state: "maybe" as never }),
        webhook: () => Promise.resolve(ok([])),
      }),
      { ...options, registered: recipient },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );

    expect(
      (error as ConformanceError).report.checks
        .filter((check) => !check.ok)
        .map((check) => check.name),
    ).toEqual([
      "validates the document it sends",
      "reports a registration state",
      "refuses an unsigned webhook",
    ]);
  });
});

describe("testEInvoiceValidator", () => {
  const valid = { type: "Invoice" as const, id: "ok", xml: "<ok/>" };
  const invalid = { type: "Invoice" as const, id: "bad", xml: "<bad/>" };

  it("passes a validator that tells them apart", async () => {
    const report = await testEInvoiceValidator(
      {
        apiVersion: 1,
        key: "v",
        validate: (document) =>
          Promise.resolve(
            document.id === "ok"
              ? { valid: true, assertions: [], validator: "v" }
              : {
                  valid: false,
                  validator: "v",
                  assertions: [
                    {
                      rule: "BR-CO-10",
                      flag: "fatal",
                      message: "x",
                      source: "en16931",
                    },
                  ],
                },
          ),
      },
      { valid, invalid },
    );

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });

  it("fails a validator that accepts everything", async () => {
    const error = await testEInvoiceValidator(
      {
        apiVersion: 1,
        key: "lax",
        validate: () =>
          Promise.resolve({ valid: true, assertions: [], validator: "lax" }),
      },
      { valid, invalid, organizationId: "o" },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );

    expect(error).toBeInstanceOf(ConformanceError);
  });
});
