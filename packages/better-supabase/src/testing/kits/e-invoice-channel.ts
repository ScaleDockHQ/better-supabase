import type { Invoice } from "../../blocks/invoices/invoices.ts";
import type {
  EInvoiceChannel,
  EInvoiceContext,
  EInvoiceDocument,
  EInvoiceTradeDocument,
} from "../../e-invoicing/channel.ts";
import type { EInvoiceEndpoint } from "../../e-invoicing/party.ts";
import type { EInvoiceValidator } from "../../e-invoicing/validate.ts";
import type { ConformanceReport } from "../conformance.ts";

import { conform, expect } from "../conformance.ts";

export interface TestEInvoiceChannelOptions {
  readonly organizationId: string;
  /** A document the channel accepts, such as the output of `peppolBis3Format`. */
  readonly document: EInvoiceDocument;
  /** The invoice behind the document. */
  readonly invoice: Invoice;
  /** A participant the channel can deliver to. */
  readonly recipient: EInvoiceEndpoint;
  /** For a channel with `lookup`: a participant that is not on the network. */
  readonly unknownRecipient?: EInvoiceEndpoint;
  /** For a channel with `registration`: a participant registered with it. */
  readonly registered?: EInvoiceEndpoint;
  /**
   * For a channel with `respond`: the message id of a received document the
   * test answers with "in process". Without it the kit doesn't send one.
   */
  readonly answerable?: string;
  /**
   * For a channel with `sendDocument`: an ordering document, such as the output
   * of `toUblOrder`, and who sends it. Without it the kit doesn't send one.
   */
  readonly tradeDocument?: {
    readonly document: EInvoiceTradeDocument;
    readonly sender: EInvoiceEndpoint;
  };
}

const states: ReadonlySet<string> = new Set([
  "queued",
  "pending",
  "delivered",
  "approved",
  "rejected",
]);

const registrations: ReadonlySet<string> = new Set([
  "not_registered",
  "sender",
  "smp_registration",
  "receiver",
  "rejected",
]);

/**
 * Runs the `EInvoiceChannel` contract against `channel`: the API version, a
 * send that returns a message id, and, for each optional method it has, a
 * participant lookup, a delivery status, a receive that returns readable
 * documents, a validation of the document, a registration state and a webhook
 * that refuses an unsigned request. Run it against an access point's test
 * environment: it sends one document, and one more with `tradeDocument`.
 */
export function testEInvoiceChannel(
  channel: EInvoiceChannel,
  options: TestEInvoiceChannelOptions,
): Promise<ConformanceReport> {
  const context: EInvoiceContext = { organizationId: options.organizationId };
  let messageId: string | undefined;

  const sent = async (): Promise<string> => {
    messageId ??= (
      await channel.send(options.document, {
        ...context,
        recipient: options.recipient,
        invoice: options.invoice,
      })
    ).messageId;

    return messageId;
  };

  return conform(`EInvoiceChannel "${channel.key}"`, [
    [
      "has apiVersion 1 and a key",
      () => {
        const version: unknown = channel.apiVersion;
        expect(version === 1, `apiVersion is ${String(version)}`);
        expect(channel.key.length > 0, "key is empty");
      },
    ],
    [
      "sends a document and returns a message id",
      async () => {
        const id = await sent();
        expect(id.length > 0, "messageId is empty");
      },
    ],
    [
      "sends an ordering document and returns a message id",
      async () => {
        if (
          channel.sendDocument === undefined ||
          options.tradeDocument === undefined
        ) {
          return;
        }

        const { document, sender } = options.tradeDocument;

        const { messageId: id } = await channel.sendDocument(document, {
          ...context,
          sender,
          recipient: options.recipient,
        });

        expect(id.length > 0, "messageId is empty");
      },
    ],
    [
      "finds a participant on the network, and not an unknown one",
      async () => {
        if (channel.lookup === undefined) {
          return;
        }

        const found = await channel.lookup(options.recipient, context);
        expect(found, "lookup did not find the recipient");

        if (options.unknownRecipient !== undefined) {
          const missing = await channel.lookup(
            options.unknownRecipient,
            context,
          );

          expect(!missing, "lookup found the unknown participant");
        }
      },
    ],
    [
      "reports a state for a sent message, with a reason when rejected",
      async () => {
        if (channel.status === undefined) {
          return;
        }

        const status = await channel.status(await sent(), context);

        expect(states.has(status.state), "status.state is not a known state");
        expect(
          status.state !== "rejected" ||
            (status.reason !== undefined && status.reason.length > 0),
          "a rejected status has no reason",
        );
      },
    ],
    [
      "receives documents that carry a message id and XML",
      async () => {
        if (channel.receive === undefined) {
          return;
        }

        for (const item of await channel.receive(context)) {
          expect(item.messageId.length > 0, "a received document has no id");
          expect(item.xml.length > 0, `${item.messageId} has no XML`);
        }
      },
    ],
    [
      "answers a received document",
      async () => {
        if (channel.respond === undefined || options.answerable === undefined) {
          return;
        }

        await channel.respond(
          { code: "IP" },
          { ...context, messageId: options.answerable },
        );
      },
    ],
    [
      "validates the document it sends",
      async () => {
        if (channel.validate === undefined) {
          return;
        }

        const validation = await channel.validate(options.document, context);

        expect(
          validation.valid,
          `the access point refused the document: ${validation.assertions
            .map((assertion) => `${assertion.rule} ${assertion.message}`)
            .join("; ")}`,
        );
      },
    ],
    [
      "reports a registration state",
      async () => {
        if (
          channel.registration === undefined ||
          options.registered === undefined
        ) {
          return;
        }

        const registration = await channel.registration(
          options.registered,
          context,
        );

        expect(
          registrations.has(registration.state),
          `registration state ${registration.state} is not a known one`,
        );
      },
    ],
    [
      "refuses an unsigned webhook",
      async () => {
        if (channel.webhook === undefined) {
          return;
        }

        const verified = await channel.webhook({
          headers: new Headers({ "content-type": "application/json" }),
          body: "{}",
        });

        expect(!verified.ok, "an unsigned webhook was accepted");
        expect(
          verified.error.status === 401,
          "an unsigned webhook is not answered 401",
        );
      },
    ],
  ]);
}

export interface TestEInvoiceValidatorOptions {
  /** A document the validator accepts. */
  readonly valid: EInvoiceDocument;
  /** A document it refuses, such as one whose totals don't add up. */
  readonly invalid: EInvoiceDocument;
  readonly organizationId?: string;
}

/**
 * Runs the `EInvoiceValidator` contract against `validator`: the API version, a
 * valid document with no fatal finding, and an invalid one with at least one
 * fatal finding that names its rule.
 */
export function testEInvoiceValidator(
  validator: EInvoiceValidator,
  options: TestEInvoiceValidatorOptions,
): Promise<ConformanceReport> {
  const context: EInvoiceContext = {
    organizationId: options.organizationId ?? "",
  };

  return conform(`EInvoiceValidator "${validator.key}"`, [
    [
      "has apiVersion 1 and a key",
      () => {
        const version: unknown = validator.apiVersion;
        expect(version === 1, `apiVersion is ${String(version)}`);
        expect(validator.key.length > 0, "key is empty");
      },
    ],
    [
      "accepts a valid document",
      async () => {
        const result = await validator.validate(options.valid, context);

        expect(
          result.valid &&
            result.assertions.every((assertion) => assertion.flag !== "fatal"),
          "the valid document was refused",
        );
      },
    ],
    [
      "refuses an invalid document and names the rule",
      async () => {
        const result = await validator.validate(options.invalid, context);
        const fatal = result.assertions.filter((a) => a.flag === "fatal");

        expect(!result.valid, "the invalid document was accepted");
        expect(fatal.length > 0, "no fatal finding");
        expect(
          fatal.every((assertion) => assertion.rule.length > 0),
          "a fatal finding has no rule",
        );
      },
    ],
  ]);
}
