import type { BlockCall } from "../../core/block-helpers.ts";
import type { Err, Result } from "../../core/result.ts";
import type {
  EInvoiceChannel,
  EInvoiceContext,
  EInvoiceDocument,
  EInvoiceFormat,
  EInvoiceNetworkState,
  EInvoiceRegistrationRole,
  EInvoiceRegistrationState,
} from "../../e-invoicing/channel.ts";
import type { EInvoiceEndpoint } from "../../e-invoicing/party.ts";
import type { UblBill } from "../../e-invoicing/read.ts";
import type {
  ApplicationResponse,
  InvoiceResponseAnswer,
  InvoiceResponseCode,
  InvoiceResponseDocument,
} from "../../e-invoicing/response-codes.ts";
import type {
  EInvoiceValidation,
  EInvoiceValidator,
} from "../../e-invoicing/validate.ts";
import type { LineInput } from "../sales-lines.ts";
import type { EInvoiceDeliveryState } from "./e-delivery-states.ts";
import type { Invoice, InvoiceInput } from "./invoices.ts";

import { sha256Hex } from "../../core/block-helpers.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  eInvoiceChannelOf,
  eInvoiceFormatOf,
} from "../../e-invoicing/channel.ts";
import { participantIdProblem } from "../../e-invoicing/identifier.ts";
import {
  invoiceResponseProblem,
  invoiceResponseStatus,
  isResponseCode,
  reasonText,
} from "../../e-invoicing/response-codes.ts";
import { eInvoiceValidatorOf } from "../../e-invoicing/validate.ts";
import { compact } from "../sales-shared.ts";
import {
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import {
  canMoveEInvoiceDelivery,
  canRecordEInvoiceResponse,
  E_INVOICE_DELIVERY_STATES,
  E_INVOICE_REGISTRATION_STATES,
} from "./e-delivery-states.ts";

/** One row of `e_invoice_deliveries`: a document a channel took or delivered. */
export interface EInvoiceDeliveryRecord {
  readonly id: string;
  readonly organizationId: string;
  /** The invoice sent, or the purchase bill a received document became. */
  readonly invoiceId?: string;
  readonly direction: "outbound" | "inbound";
  readonly format?: string;
  readonly channel: string;
  /** The channel's id for the document; a `ready` one has none yet. */
  readonly messageId?: string;
  readonly state: EInvoiceDeliveryState;
  /** Why the network rejected it, or why a received one is unmatched. */
  readonly reason?: string;
  /**
   * The last invoice response on the document: the buyer's for an outbound one,
   * the app's own for an inbound one.
   */
  readonly responseCode?: InvoiceResponseCode;
  /** SHA-256 of the document's XML. */
  readonly documentHash?: string;
  /**
   * The document crossed the network, so it is a fiscal record the app keeps
   * for the retention period (seven years in the Netherlands, ten in Belgium).
   * Set once a channel gave it a message id and never cleared; the
   * data-lifecycle fiscal retention hold keys on it.
   */
  readonly retentionRequired: boolean;
  readonly createdAt?: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
}

/** What `sendEInvoice` did. */
export interface EInvoiceDelivery {
  readonly delivery: EInvoiceDeliveryRecord;
  readonly document: EInvoiceDocument;
}

/** What `syncEInvoices` found. */
export interface EInvoiceSync {
  readonly checked: number;
  /**
   * Deliveries that moved to another state, `delivered` and `rejected`
   * included.
   */
  readonly moved: number;
  readonly delivered: number;
  readonly rejected: number;
}

/** What `applyEInvoiceStatus` did. */
export interface EInvoiceStatusApplied {
  readonly delivery: EInvoiceDeliveryRecord;
  /** False when the delivery was already there or past it (a late webhook). */
  readonly changed: boolean;
}

/** An organization's or legal entity's participant id and its SMP registration. */
export interface EInvoiceRegistrationRecord {
  readonly partyKind: "organization" | "legal_entity";
  readonly partyId: string;
  readonly endpoint: EInvoiceEndpoint;
  readonly registration: EInvoiceRegistrationState;
  /** The channel that holds the registration. */
  readonly channel?: string;
  readonly reason?: string;
  readonly updatedAt?: Temporal.Instant;
}

/** The party a participant id belongs to, from `findEInvoiceParty`. */
export interface EInvoicePartyMatch {
  readonly organizationId: string;
  readonly partyKind: EInvoicePartyKind;
  readonly partyId: string;
}

/** What `receiveEInvoices` did with each document the channel had. */
export interface EInvoiceReceipt {
  /** Purchase bills created. */
  readonly created: readonly EInvoiceDeliveryRecord[];
  /** Documents already in the log. */
  readonly skipped: number;
  /** Documents logged as `unmatched`: no known supplier, or unreadable. */
  readonly unmatched: readonly EInvoiceDeliveryRecord[];
}

/** The participant ids of an invoice's seller and buyer. */
export interface EInvoiceEndpoints {
  readonly seller?: EInvoiceEndpoint;
  readonly buyer?: EInvoiceEndpoint;
}

export type EInvoicePartyKind = "organization" | "legal_entity" | "company";

export interface SendEInvoiceOptions {
  /** Defaults to the channel's own format; pass `peppolBis3Format(...)`. */
  readonly format: EInvoiceFormat;
  readonly channel: EInvoiceChannel;
  /** Send again after a rejection, or when the first send is still pending. */
  readonly resend?: boolean;
  /**
   * Checks the rendered document before it leaves; a fatal finding refuses the
   * send (`E_INVOICE_INVALID`) and nothing is logged. Pass
   * `coreRulesValidator()`, `channelValidator(channel)` or both with
   * `allValidators`.
   */
  readonly validator?: EInvoiceValidator | undefined;
  readonly signal?: AbortSignal;
}

/** E-invoice delivery on the invoices client. */
export interface InvoiceEDelivery<I> {
  /**
   * Renders an issued invoice or credit note with `format`, checks the buyer
   * with `channel.lookup` when it has one, validates it with `validator`, logs
   * it as `ready`, sends it, and moves it to `queued` (or the state the channel
   * reports). A send that throws leaves the `ready` row, which the next call
   * reuses. Needs `invoices.send` and a participant id on the buyer's company.
   * An invoice already queued, pending, delivered or approved is refused unless
   * `resend` is set.
   */
  sendEInvoice(
    input: { readonly invoice: I } & SendEInvoiceOptions,
  ): AsyncResult<EInvoiceDelivery>;
  /**
   * Logs a document the channel already accepted, as `queued`. Use it with the
   * message id a failed `sendEInvoice` names instead of sending again; the same
   * channel and message id return the first row.
   */
  recordEInvoiceDelivery(input: {
    readonly invoice: I;
    readonly channel: string;
    readonly format: string;
    readonly messageId: string;
  }): AsyncResult<EInvoiceDeliveryRecord>;
  /**
   * Moves the delivery a channel knows by `messageId` to the state a status
   * report or webhook gives, when the log allows the move. A report of the same
   * or an older state changes nothing (`changed: false`), so a late or repeated
   * webhook is harmless. Without `organizationId` it searches every
   * organization, which needs the service role.
   */
  applyEInvoiceStatus(input: {
    readonly channel: string;
    readonly messageId: string;
    readonly state: EInvoiceNetworkState;
    readonly reason?: string;
    /**
     * The invoice response code behind the report. The log keeps it and moves
     * the delivery to the state it stands for.
     */
    readonly responseCode?: InvoiceResponseCode;
    readonly organizationId?: string;
  }): AsyncResult<EInvoiceStatusApplied>;
  /**
   * Applies a Peppol invoice response (read with `parseApplicationResponse`) to
   * the delivery it answers: `AP`, `CA` and `PD` approve it, `RE` rejects it
   * with the reasons, and `AB`, `IP` and `UQ` leave it open. The log keeps the
   * code as `responseCode`; a repeated or older one changes nothing.
   */
  applyInvoiceResponse(input: {
    readonly channel: string;
    readonly messageId: string;
    readonly response: Pick<ApplicationResponse, "code" | "reasons"> &
      Partial<Pick<ApplicationResponse, "kind">>;
    readonly organizationId?: string;
  }): AsyncResult<EInvoiceStatusApplied>;
  /**
   * Answers the seller of a received e-invoice with `channel.respond` and
   * records the code on its delivery: `UQ` questions it, `AP` and `CA` approve
   * it, `RE` rejects it and `PD` says it is paid. An answer already given, or
   * one the log can't take any more, sends nothing (`changed: false`). It
   * doesn't issue or void the purchase bill; see `acceptEInvoice`. Needs
   * `invoices.send`.
   */
  respondToEInvoice(input: {
    readonly organizationId: string;
    /** The purchase bill the document became. */
    readonly invoiceId: string;
    readonly channel: EInvoiceChannel;
    readonly answer: InvoiceResponseAnswer;
    /** The answer as UBL, for an access point that takes the document. */
    readonly document?: InvoiceResponseDocument;
    readonly signal?: AbortSignal;
  }): AsyncResult<EInvoiceStatusApplied>;
  /**
   * Accepts a purchase bill that arrived over the network in one step: issues
   * the draft bill and moves its received document to `approved`. A bill with
   * no received document is `E_INVOICE_DELIVERY_NOT_FOUND`, one already
   * approved or rejected `E_INVOICE_STATE_INVALID`. Needs `invoices.send`.
   */
  acceptEInvoice(input: {
    readonly organizationId: string;
    readonly invoiceId: string;
    readonly issuedOn?: Temporal.PlainDate | undefined;
  }): AsyncResult<{
    readonly invoice: I;
    readonly delivery: EInvoiceDeliveryRecord;
  }>;
  /** The delivery a channel knows by a message id, or `undefined`. */
  findEInvoiceDelivery(input: {
    readonly channel: string;
    readonly messageId: string;
    readonly organizationId?: string;
  }): AsyncResult<EInvoiceDeliveryRecord | undefined>;
  /**
   * The party that has a participant id. Without `organizationId` it searches
   * every organization (service role): a webhook finds the receiver of an
   * inbound document this way.
   */
  findEInvoiceParty(input: {
    readonly endpoint: EInvoiceEndpoint;
    readonly organizationId?: string;
  }): AsyncResult<EInvoicePartyMatch | undefined>;
  /**
   * Asks the channel about every queued and pending delivery and records the
   * answer.
   */
  syncEInvoices(input: {
    readonly organizationId: string;
    readonly channel: EInvoiceChannel;
    readonly signal?: AbortSignal;
  }): AsyncResult<EInvoiceSync>;
  /**
   * Takes the documents the channel has for the organization and creates a
   * purchase bill for each whose sender is a known company. The log makes a
   * replay add nothing.
   */
  receiveEInvoices(
    input: { readonly organizationId: string } & ReceiveEInvoicesOptions,
  ): AsyncResult<EInvoiceReceipt>;
  /**
   * Sets, or with `null` clears, the participant id of an organization, legal
   * entity or company.
   */
  setEInvoiceEndpoint(input: {
    readonly organizationId: string;
    readonly partyKind: EInvoicePartyKind;
    readonly partyId: string;
    readonly endpoint: EInvoiceEndpoint | null;
  }): AsyncResult<EInvoiceEndpoint | null>;
  /** The participant ids of an invoice's seller and buyer. */
  eInvoiceEndpoints(invoiceId: string): AsyncResult<EInvoiceEndpoints>;
  /**
   * Registers the organization or a legal entity at the channel's SMP with its
   * participant id (`channel.register`) and records where it stands. Needs
   * `invoices.manage` and an endpoint set with `setEInvoiceEndpoint`.
   */
  registerEInvoiceParticipant(input: {
    readonly organizationId: string;
    readonly partyKind: "organization" | "legal_entity";
    readonly partyId: string;
    readonly channel: EInvoiceChannel;
    /** Defaults to `receiver`. */
    readonly role?: EInvoiceRegistrationRole;
    /** The Peppol Directory name and country. */
    readonly name?: string;
    readonly country?: string;
    readonly signal?: AbortSignal;
  }): AsyncResult<EInvoiceRegistrationRecord>;
  /**
   * Asks the channel where each registered party stands
   * (`channel.registration`) and records the answer.
   */
  syncEInvoiceRegistrations(input: {
    readonly organizationId: string;
    readonly channel: EInvoiceChannel;
    readonly signal?: AbortSignal;
  }): AsyncResult<readonly EInvoiceRegistrationRecord[]>;
  /**
   * Records a registration state the channel reported some other way, such as a
   * webhook.
   */
  setEInvoiceRegistration(input: {
    readonly organizationId: string;
    readonly partyKind: "organization" | "legal_entity";
    readonly partyId: string;
    readonly channel: string;
    readonly registration: EInvoiceRegistrationState;
    readonly reason?: string;
  }): AsyncResult<EInvoiceRegistrationRecord>;
  /** The organization's own participant ids with their SMP registration. */
  eInvoiceRegistrations(
    organizationId: string,
  ): AsyncResult<readonly EInvoiceRegistrationRecord[]>;
  /** The delivery log, newest first. */
  eInvoiceDeliveries(input: {
    readonly organizationId: string;
    readonly direction?: "outbound" | "inbound";
    readonly state?: EInvoiceDeliveryState;
    readonly invoiceId?: string;
  }): AsyncResult<readonly EInvoiceDeliveryRecord[]>;
}

export interface ReceiveEInvoicesOptions {
  /**
   * Reads a received UBL document into a purchase bill: pass `fromUbl` from
   * `better-supabase/e-invoicing`, bound to the options it needs. The block
   * doesn't import the reader, so apps that only send keep their bundle small.
   * A throw leaves the document unmatched with the error message.
   */
  readonly readUbl: (xml: string) => Promise<UblBill>;
  readonly channel: EInvoiceChannel;
  /** Fetch only these documents, such as the one a webhook announced. */
  readonly messageIds?: readonly string[];
  readonly signal?: AbortSignal;
}

const STATES = E_INVOICE_DELIVERY_STATES;
const REGISTRATION_STATES = E_INVOICE_REGISTRATION_STATES;

function responseCodeOf(value: unknown): InvoiceResponseCode | undefined {
  const code = optionalText(value);

  return isResponseCode(code) ? code : undefined;
}

function deliveryOf(value: unknown): EInvoiceDeliveryRecord {
  const row = recordOf(value, "e-invoice delivery");
  const state = STATES.find((s) => s === row["state"]);

  if (state === undefined) {
    throw new TypeError(
      `Unknown e-invoice delivery state: ${String(row["state"])}`,
    );
  }

  return compact<EInvoiceDeliveryRecord>({
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    invoiceId: optionalText(row["invoiceId"]),
    direction: row["direction"] === "inbound" ? "inbound" : "outbound",
    format: optionalText(row["format"]),
    channel: textOf(row["channel"]),
    messageId: optionalText(row["messageId"]),
    state,
    reason: optionalText(row["reason"]),
    responseCode: responseCodeOf(row["responseCode"]),
    documentHash: optionalText(row["documentHash"]),
    retentionRequired: row["retentionRequired"] === true,
    createdAt: optionalInstant(row["createdAt"]),
    updatedAt: optionalInstant(row["updatedAt"]),
  });
}

function endpointOf(value: unknown): EInvoiceEndpoint | undefined {
  if (value === null || value === undefined) {
    return undefined;
  }

  const row = recordOf(value, "e-invoice endpoint");

  return { scheme: textOf(row["scheme"]), id: textOf(row["id"]) };
}

function endpointsOf(value: unknown): EInvoiceEndpoints {
  const row = recordOf(value, "e-invoice endpoints");
  const seller = endpointOf(row["seller"]);
  const buyer = endpointOf(row["buyer"]);

  return {
    ...(seller === undefined ? {} : { seller }),
    ...(buyer === undefined ? {} : { buyer }),
  };
}

function registrationOf(value: unknown): EInvoiceRegistrationRecord {
  const row = recordOf(value, "e-invoice registration");

  const registration = REGISTRATION_STATES.find(
    (s) => s === row["registration"],
  );

  if (registration === undefined) {
    throw new TypeError(
      `Unknown e-invoice registration: ${String(row["registration"])}`,
    );
  }

  return compact<EInvoiceRegistrationRecord>({
    partyKind:
      row["partyKind"] === "legal_entity" ? "legal_entity" : "organization",
    partyId: textOf(row["partyId"]),
    endpoint: { scheme: textOf(row["scheme"]), id: textOf(row["id"]) },
    registration,
    channel: optionalText(row["channel"]),
    reason: optionalText(row["reason"]),
    updatedAt: optionalInstant(row["updatedAt"]),
  });
}

const PARTY_KINDS: readonly EInvoicePartyKind[] = [
  "organization",
  "legal_entity",
  "company",
];

function partyMatchOf(value: unknown): EInvoicePartyMatch | undefined {
  if (value === null || value === undefined) {
    return undefined;
  }

  const row = recordOf(value, "e-invoice party");
  const partyKind = PARTY_KINDS.find((kind) => kind === row["partyKind"]);

  return partyKind === undefined
    ? undefined
    : {
        organizationId: textOf(row["organizationId"]),
        partyKind,
        partyId: textOf(row["partyId"]),
      };
}

const invalid = (message: string, hint: string): Err =>
  err({ kind: "invalid_input", message, status: 422, hint });

/** The fatal findings of a validation, for an error message. */
function findingsOf(validation: EInvoiceValidation): string {
  return validation.assertions
    .filter((assertion) => assertion.flag === "fatal")
    .slice(0, 10)
    .map((assertion) => `${assertion.rule}: ${assertion.message}`)
    .join("; ");
}

/** The e-invoice delivery methods of the invoices client. */
export function invoiceEDelivery<F extends object>(
  call: BlockCall,
  create: (input: {
    organizationId: string;
    input: InvoiceInput<F>;
    lines: readonly LineInput[];
  }) => AsyncResult<Invoice<F>>,
  issue: (input: {
    invoiceId: string;
    issuedOn?: Temporal.PlainDate | undefined;
  }) => AsyncResult<Invoice<F>>,
): InvoiceEDelivery<Invoice<F>> {
  const record = (
    organizationId: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<{
    readonly created: boolean;
    readonly delivery: EInvoiceDeliveryRecord;
  }> =>
    call(
      "record_e_invoice_delivery",
      { tenant: organizationId, ...args },
      (value) => {
        const row = recordOf(value, "record_e_invoice_delivery");

        return {
          created: row["created"] === true,
          delivery: deliveryOf(row["delivery"]),
        };
      },
    );

  const move = (
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<EInvoiceDeliveryRecord> =>
    call("set_e_invoice_delivery_state", args, deliveryOf);

  const respond = (
    delivery: EInvoiceDeliveryRecord,
    code: InvoiceResponseCode,
    reason: string | undefined,
  ): AsyncResult<EInvoiceStatusApplied> =>
    call(
      "record_e_invoice_response",
      { delivery: delivery.id, response_code: code, reason: reason ?? null },
      (value) => {
        const row = recordOf(value, "record_e_invoice_response");

        return {
          delivery: deliveryOf(row["delivery"]),
          changed: row["changed"] === true,
        };
      },
    );

  const client: InvoiceEDelivery<Invoice<F>> = {
    sendEInvoice: ({ invoice, ...options }) =>
      AsyncResult.from(async () => {
        if (invoice.status === "draft" || invoice.status === "void") {
          return invalid(
            `a ${invoice.status} invoice can't be sent as an e-invoice`,
            "E_INVOICE_NOT_ISSUED",
          );
        }

        const format = eInvoiceFormatOf(options.format);
        const channel = eInvoiceChannelOf(options.channel);

        const endpoints = await client.eInvoiceEndpoints(invoice.id);

        if (!endpoints.ok) {
          return endpoints;
        }

        const { buyer } = endpoints.data;

        if (buyer === undefined) {
          return invalid(
            "the buyer has no e-invoice participant id; set one with setEInvoiceEndpoint",
            "E_INVOICE_NO_RECIPIENT",
          );
        }

        const sent = await client.eInvoiceDeliveries({
          organizationId: invoice.organizationId,
          direction: "outbound",
          invoiceId: invoice.id,
        });

        if (!sent.ok) {
          return sent;
        }

        if (
          options.resend !== true &&
          sent.data.some((row) =>
            ["queued", "pending", "delivered", "approved"].includes(row.state),
          )
        ) {
          return invalid(
            "this invoice was already sent; pass resend to send it again",
            "E_INVOICE_ALREADY_SENT",
          );
        }

        const context: EInvoiceContext = {
          organizationId: invoice.organizationId,
          endpoints: endpoints.data,
          ...(options.signal ? { signal: options.signal } : {}),
        };

        if (channel.lookup !== undefined) {
          const reachable = await channel.lookup(buyer, context);

          if (!reachable) {
            return invalid(
              `${buyer.scheme}:${buyer.id} is not on ${channel.key}`,
              "E_INVOICE_RECIPIENT_UNREACHABLE",
            );
          }
        }

        const document = await format.render(invoice, context);

        if (options.validator !== undefined) {
          const validation = await eInvoiceValidatorOf(
            options.validator,
          ).validate(document, context);

          if (!validation.valid) {
            return invalid(
              `the document fails validation (${validation.validator}): ${findingsOf(validation)}`,
              "E_INVOICE_INVALID",
            );
          }
        }

        const hash = await sha256Hex(document.xml);

        const waiting = sent.data.find(
          (row) => row.state === "ready" && row.channel === channel.key,
        );

        let ready: EInvoiceDeliveryRecord;

        if (waiting === undefined) {
          const logged = await record(invoice.organizationId, {
            direction: "outbound",
            channel: channel.key,
            state: "ready",
            format: format.key,
            invoice: invoice.id,
            document_hash: hash,
          });

          if (!logged.ok) {
            return logged;
          }

          ready = logged.data.delivery;
        } else {
          ready = waiting;
        }

        const accepted = await channel.send(document, {
          ...context,
          recipient: buyer,
          invoice,
        });

        const queued = await move({
          delivery: ready.id,
          state: "queued",
          message_id: accepted.messageId,
        });

        const moved =
          queued.ok &&
          accepted.state !== undefined &&
          canMoveEInvoiceDelivery("queued", accepted.state)
            ? await move({ delivery: ready.id, state: accepted.state })
            : queued;

        if (!moved.ok) {
          return err({
            ...moved.error,
            message: `${channel.key} accepted the document as ${accepted.messageId}, but logging it failed: ${moved.error.message}. Call applyEInvoiceStatus with that message id once it is logged, or recordEInvoiceDelivery, instead of sending again.`,
          });
        }

        return ok({ delivery: moved.data, document });
      }),
    applyEInvoiceStatus: ({
      channel,
      messageId,
      state,
      reason,
      responseCode,
      organizationId,
    }) =>
      AsyncResult.from(async (): Promise<Result<EInvoiceStatusApplied>> => {
        const found = await client.findEInvoiceDelivery({
          channel,
          messageId,
          ...(organizationId === undefined ? {} : { organizationId }),
        });

        if (!found.ok) {
          return found;
        }

        const delivery = found.data;

        if (delivery === undefined) {
          return err({
            kind: "not_found",
            message: `no delivery on ${channel} has message id ${messageId}`,
            status: 404,
            hint: "E_INVOICE_DELIVERY_NOT_FOUND",
          });
        }

        if (responseCode !== undefined) {
          return canRecordEInvoiceResponse(delivery, responseCode)
            ? respond(delivery, responseCode, reason)
            : ok({ delivery, changed: false });
        }

        if (!canMoveEInvoiceDelivery(delivery.state, state)) {
          return ok({ delivery, changed: false });
        }

        return move({
          delivery: delivery.id,
          state,
          reason: reason ?? null,
        }).map((moved) => ({ delivery: moved, changed: true }));
      }),
    applyInvoiceResponse: ({ response, ...input }) => {
      const reason = reasonText(response.reasons);

      return client.applyEInvoiceStatus(
        response.kind === "message_level_response"
          ? { ...input, ...invoiceResponseStatus(response) }
          : {
              ...input,
              ...invoiceResponseStatus(response),
              ...(reason === "" ? {} : { reason }),
              responseCode: response.code,
            },
      );
    },
    respondToEInvoice: ({ organizationId, invoiceId, answer, ...options }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);
        const problem = invoiceResponseProblem(answer);

        if (problem !== undefined) {
          return invalid(
            `the invoice response is not valid: ${problem}`,
            "E_INVOICE_RESPONSE_INVALID",
          );
        }

        if (channel.respond === undefined) {
          return invalid(
            `channel ${channel.key} can't send invoice responses`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const rows = await client.eInvoiceDeliveries({
          organizationId,
          direction: "inbound",
          invoiceId,
        });

        if (!rows.ok) {
          return rows;
        }

        const delivery = rows.data.find((row) => row.channel === channel.key);

        if (delivery?.messageId === undefined) {
          return err({
            kind: "not_found",
            message: `invoice ${invoiceId} was not received over ${channel.key}`,
            status: 404,
            hint: "E_INVOICE_DELIVERY_NOT_FOUND",
          });
        }

        if (!canRecordEInvoiceResponse(delivery, answer.code)) {
          return ok({ delivery, changed: false });
        }

        const endpoints = await client.eInvoiceEndpoints(invoiceId);

        if (!endpoints.ok) {
          return endpoints;
        }

        await channel.respond(answer, {
          organizationId,
          messageId: delivery.messageId,
          endpoints: endpoints.data,
          ...(options.document === undefined
            ? {}
            : { document: options.document }),
          ...(options.signal ? { signal: options.signal } : {}),
        });

        const recorded = await respond(
          delivery,
          answer.code,
          reasonText(answer.reasons ?? []),
        );

        return recorded.ok
          ? recorded
          : err({
              ...recorded.error,
              message: `${channel.key} sent the ${answer.code} response, but logging it failed: ${recorded.error.message}. Call applyEInvoiceStatus with the message id and responseCode instead of answering again.`,
            });
      }),
    acceptEInvoice: ({ organizationId, invoiceId, issuedOn }) =>
      AsyncResult.from(async () => {
        const rows = await client.eInvoiceDeliveries({
          organizationId,
          direction: "inbound",
          invoiceId,
        });

        if (!rows.ok) {
          return rows;
        }

        const row = rows.data[0];

        if (row === undefined) {
          return err({
            kind: "not_found",
            message: `invoice ${invoiceId} has no received e-invoice`,
            status: 404,
            hint: "E_INVOICE_DELIVERY_NOT_FOUND",
          });
        }

        if (!canMoveEInvoiceDelivery(row.state, "approved")) {
          return invalid(
            `the received e-invoice is ${row.state}, so it can't be accepted`,
            "E_INVOICE_STATE_INVALID",
          );
        }

        const issued = await issue({ invoiceId, issuedOn });

        if (!issued.ok) {
          return issued;
        }

        const moved = await move({ delivery: row.id, state: "approved" });

        if (!moved.ok) {
          return err({
            ...moved.error,
            message: `bill ${invoiceId} was issued, but approving its e-invoice failed: ${moved.error.message}`,
          });
        }

        return ok({ invoice: issued.data, delivery: moved.data });
      }),
    findEInvoiceDelivery: ({ channel, messageId, organizationId }) =>
      call(
        "find_e_invoice_delivery",
        { channel, message_id: messageId, tenant: organizationId ?? null },
        (value) =>
          value === null || value === undefined ? undefined : deliveryOf(value),
      ),
    findEInvoiceParty: ({ endpoint, organizationId }) =>
      call(
        "find_e_endpoint_party",
        {
          tenant: organizationId ?? null,
          scheme: endpoint.scheme,
          endpoint_id: endpoint.id,
        },
        partyMatchOf,
      ),
    recordEInvoiceDelivery: ({ invoice, ...input }) =>
      record(invoice.organizationId, {
        direction: "outbound",
        channel: input.channel,
        message_id: input.messageId,
        format: input.format,
        invoice: invoice.id,
      }).map((logged) => logged.delivery),
    syncEInvoices: ({ organizationId, ...options }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);

        if (channel.status === undefined) {
          return invalid(
            `channel ${channel.key} can't report delivery status`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const open: EInvoiceDeliveryRecord[] = [];

        for (const state of ["queued", "pending"] as const) {
          const rows = await client.eInvoiceDeliveries({
            organizationId,
            direction: "outbound",
            state,
          });

          if (!rows.ok) {
            return rows;
          }

          open.push(...rows.data);
        }

        const context: EInvoiceContext = {
          organizationId,
          ...(options.signal ? { signal: options.signal } : {}),
        };

        let checked = 0;
        let moved = 0;
        let delivered = 0;
        let rejected = 0;

        for (const row of open) {
          if (row.channel !== channel.key || row.messageId === undefined) {
            continue;
          }

          checked += 1;

          const status = await channel.status(row.messageId, context);

          if (!canMoveEInvoiceDelivery(row.state, status.state)) {
            continue;
          }

          const next = await move({
            delivery: row.id,
            state: status.state,
            reason: status.reason ?? null,
          });

          if (!next.ok) {
            return next;
          }

          moved += 1;

          if (status.state === "delivered") {
            delivered += 1;
          } else if (status.state === "rejected") {
            rejected += 1;
          }
        }

        return ok({ checked, moved, delivered, rejected });
      }),
    receiveEInvoices: ({ organizationId, ...options }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);

        if (channel.receive === undefined) {
          return invalid(
            `channel ${channel.key} can't receive documents`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const received = await channel.receive({
          organizationId,
          ...(options.messageIds ? { messageIds: options.messageIds } : {}),
          ...(options.signal ? { signal: options.signal } : {}),
        });

        const created: EInvoiceDeliveryRecord[] = [];
        const unmatched: EInvoiceDeliveryRecord[] = [];
        let skipped = 0;

        for (const item of received) {
          const hash = await sha256Hex(item.xml);

          const logged = await record(organizationId, {
            direction: "inbound",
            channel: channel.key,
            message_id: item.messageId,
            document_hash: hash,
          });

          if (!logged.ok) {
            return logged;
          }

          if (!logged.data.created) {
            skipped += 1;
            continue;
          }

          const outcome = await billOf(
            organizationId,
            item.xml,
            item.sender,
            options.readUbl,
          );

          if (outcome.kind === "unmatched") {
            const row = await move({
              delivery: logged.data.delivery.id,
              state: "unmatched",
              reason: outcome.reason,
            });

            if (!row.ok) {
              return row;
            }

            unmatched.push(row.data);
            continue;
          }

          const bill = await create({
            organizationId,
            // SAFETY: the bill's input carries no extra columns, so it fits InvoiceInput<F>.
            input: {
              ...outcome.bill.input,
              direction: "purchase",
              company: { type: "company", id: outcome.companyId },
            },
            lines: outcome.bill.lines,
          });

          if (!bill.ok) {
            return bill;
          }

          const row = await move({
            delivery: logged.data.delivery.id,
            state: "received",
            invoice: bill.data.id,
          });

          if (!row.ok) {
            return row;
          }

          created.push(row.data);
        }

        return ok({ created, skipped, unmatched });
      }),
    setEInvoiceEndpoint: ({ organizationId, partyKind, partyId, endpoint }) => {
      const problem =
        endpoint === null ? undefined : participantIdProblem(endpoint);

      if (problem !== undefined) {
        return AsyncResult.from(() =>
          Promise.resolve(
            invalid(
              `${endpoint?.scheme}:${endpoint?.id} is not valid: ${problem}`,
              "E_INVOICE_ENDPOINT_INVALID",
            ),
          ),
        );
      }

      return call(
        "set_invoice_e_endpoint",
        {
          tenant: organizationId,
          party_kind: partyKind,
          party_id: partyId,
          scheme: endpoint?.scheme ?? null,
          endpoint_id: endpoint?.id ?? null,
        },
        (value) => endpointOf(value) ?? null,
      );
    },
    eInvoiceEndpoints: (invoiceId) =>
      call("e_invoice_endpoints", { invoice: invoiceId }, endpointsOf),
    registerEInvoiceParticipant: ({
      organizationId,
      partyKind,
      partyId,
      ...options
    }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);

        if (channel.register === undefined) {
          return invalid(
            `channel ${channel.key} can't register participants`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const parties = await client.eInvoiceRegistrations(organizationId);

        if (!parties.ok) {
          return parties;
        }

        const party = parties.data.find(
          (row) => row.partyKind === partyKind && row.partyId === partyId,
        );

        if (party === undefined) {
          return invalid(
            "the party has no e-invoice participant id; set one with setEInvoiceEndpoint",
            "E_INVOICE_ENDPOINT_MISSING",
          );
        }

        const registration = await channel.register(party.endpoint, {
          organizationId,
          role: options.role ?? "receiver",
          ...(options.name === undefined ? {} : { name: options.name }),
          ...(options.country === undefined
            ? {}
            : { country: options.country }),
          ...(options.signal ? { signal: options.signal } : {}),
        });

        return client.setEInvoiceRegistration({
          organizationId,
          partyKind,
          partyId,
          channel: channel.key,
          registration: registration.state,
          ...(registration.reason === undefined
            ? {}
            : { reason: registration.reason }),
        });
      }),
    syncEInvoiceRegistrations: ({ organizationId, ...options }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);

        if (channel.registration === undefined) {
          return invalid(
            `channel ${channel.key} can't report registrations`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const parties = await client.eInvoiceRegistrations(organizationId);

        if (!parties.ok) {
          return parties;
        }

        const updated: EInvoiceRegistrationRecord[] = [];

        for (const party of parties.data) {
          if (party.channel !== channel.key) {
            continue;
          }

          const registration = await channel.registration(party.endpoint, {
            organizationId,
            ...(options.signal ? { signal: options.signal } : {}),
          });

          if (
            registration.state === party.registration &&
            registration.reason === party.reason
          ) {
            updated.push(party);
            continue;
          }

          const saved = await client.setEInvoiceRegistration({
            organizationId,
            partyKind: party.partyKind,
            partyId: party.partyId,
            channel: channel.key,
            registration: registration.state,
            ...(registration.reason === undefined
              ? {}
              : { reason: registration.reason }),
          });

          if (!saved.ok) {
            return saved;
          }

          updated.push(saved.data);
        }

        return ok(updated);
      }),
    setEInvoiceRegistration: ({
      organizationId,
      partyKind,
      partyId,
      ...input
    }) =>
      call(
        "set_e_invoice_registration",
        {
          tenant: organizationId,
          party_kind: partyKind,
          party_id: partyId,
          channel: input.channel,
          registration: input.registration,
          reason: input.reason ?? null,
        },
        registrationOf,
      ),
    eInvoiceRegistrations: (organizationId) =>
      call(
        "list_e_invoice_registrations",
        { tenant: organizationId },
        (value) =>
          value === null || value === undefined
            ? []
            : recordsOf(value, "e-invoice registrations").map(registrationOf),
      ),
    eInvoiceDeliveries: ({ organizationId, ...options }) =>
      call(
        "list_e_invoice_deliveries",
        {
          tenant: organizationId,
          direction: options.direction ?? null,
          state: options.state ?? null,
          invoice: options.invoiceId ?? null,
        },
        (value) =>
          value === null || value === undefined
            ? []
            : recordsOf(value, "e-invoice deliveries").map(deliveryOf),
      ),
  };

  async function billOf(
    organizationId: string,
    xml: string,
    sender: EInvoiceEndpoint | undefined,
    readUbl: ReceiveEInvoicesOptions["readUbl"],
  ): Promise<
    | {
        readonly kind: "bill";
        readonly bill: UblBill;
        readonly companyId: string;
      }
    | { readonly kind: "unmatched"; readonly reason: string }
  > {
    let bill: UblBill;

    try {
      bill = await readUbl(xml);
    } catch (cause) {
      return {
        kind: "unmatched",
        reason: cause instanceof Error ? cause.message : "unreadable document",
      };
    }

    const supplier = sender ?? bill.seller.endpoint;

    const found = await call(
      "find_e_endpoint_party",
      {
        tenant: organizationId,
        scheme: supplier.scheme,
        endpoint_id: supplier.id,
      },
      (value) =>
        value === null || value === undefined
          ? undefined
          : recordOf(value, "find_e_endpoint_party"),
    );

    const party = found.ok ? found.data : undefined;

    if (party === undefined || party["partyKind"] !== "company") {
      return {
        kind: "unmatched",
        reason: `no company has ${supplier.scheme}:${supplier.id}`,
      };
    }

    return { kind: "bill", bill, companyId: textOf(party["partyId"]) };
  }

  return client;
}
