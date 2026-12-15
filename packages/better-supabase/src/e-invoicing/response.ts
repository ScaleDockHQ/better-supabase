import type { XmlParserModule } from "../core/xml.ts";
import type { EInvoiceNetworkState } from "./channel.ts";
import type { EInvoiceEndpoint } from "./party.ts";

import { temporal } from "../core/temporal-required.ts";
import { el, getXmlParser } from "../core/xml.ts";
import {
  INVOICE_RESPONSE_CUSTOMIZATION,
  INVOICE_RESPONSE_PROFILE,
} from "./profiles.ts";
import { attribute, child, children, text } from "./ubl-tree.ts";

/**
 * The response codes of the Peppol BIS Invoice Response 3 (UNCL4343 subset) and
 * the Message Level Response, with what each says.
 */
export const INVOICE_RESPONSE_CODES = {
  AB: "Message acknowledged",
  IP: "In process",
  UQ: "Under query",
  CA: "Conditionally accepted",
  RE: "Rejected",
  AP: "Accepted",
  PD: "Paid",
} as const;

/** A code of `INVOICE_RESPONSE_CODES`. */
export type InvoiceResponseCode = keyof typeof INVOICE_RESPONSE_CODES;

const CODES: readonly string[] = Object.keys(INVOICE_RESPONSE_CODES);

/** Whether a value is a code of `INVOICE_RESPONSE_CODES`. */
export function isResponseCode(
  value: string | undefined,
): value is InvoiceResponseCode {
  return value !== undefined && CODES.includes(value);
}

/** A reason for a response: a status reason code and its text. */
export interface InvoiceResponseReason {
  /** An OPStatusReason code such as `REF`, or an MLR code such as `SYN`. */
  readonly code?: string;
  readonly text?: string;
}

/** A Peppol application response a receiver sent back for a document. */
export interface ApplicationResponse {
  /**
   * `invoice_response` (the buyer's answer, BIS Invoice Response 3) or
   * `message_level_response` (the receiver's access point reporting whether it
   * could read the document, MLR).
   */
  readonly kind: "invoice_response" | "message_level_response";
  /** The response's own id. */
  readonly id: string;
  readonly code: InvoiceResponseCode;
  /** The number of the invoice the response is about. */
  readonly documentId?: string;
  readonly issuedAt?: Temporal.Instant;
  readonly sender?: EInvoiceEndpoint;
  readonly receiver?: EInvoiceEndpoint;
  readonly reasons: readonly InvoiceResponseReason[];
}

/** The `OPStatusReason` codes: why an invoice is questioned or rejected. */
export const INVOICE_RESPONSE_REASONS = {
  NON: "No issue",
  REF: "References incorrect",
  LEG: "Legal information incorrect",
  REC: "Receiver unknown",
  QUA: "Item quality insufficient",
  DEL: "Delivery issues",
  PRI: "Prices incorrect",
  QTY: "Quantity incorrect",
  ITM: "Items incorrect",
  PAY: "Payment terms incorrect",
  UNR: "Not recognized",
  FIN: "Finance incorrect",
  PPD: "Partially paid",
  OTH: "Other",
} as const;

/** A code of `INVOICE_RESPONSE_REASONS`. */
export type InvoiceResponseReasonCode = keyof typeof INVOICE_RESPONSE_REASONS;

/** The `OPStatusAction` codes: what the buyer asks the seller to do. */
export const INVOICE_RESPONSE_ACTIONS = {
  NOA: "No action required",
  PIN: "Provide information",
  NIN: "Issue new invoice",
  CNF: "Credit fully",
  CNP: "Credit partially",
  CNA: "Credit the amount",
  OTH: "Other",
} as const;

/** A code of `INVOICE_RESPONSE_ACTIONS`. */
export type InvoiceResponseActionCode = keyof typeof INVOICE_RESPONSE_ACTIONS;

/** What a buyer answers a seller about an invoice. */
export interface InvoiceResponseAnswer {
  readonly code: InvoiceResponseCode;
  /** Why; `CA`, `UQ` and `RE` need at least one. */
  readonly reasons?: readonly {
    readonly code: InvoiceResponseReasonCode;
    readonly text?: string;
  }[];
  /** What the seller should do, such as issue a new invoice (`NIN`). */
  readonly actions?: readonly {
    readonly code: InvoiceResponseActionCode;
    readonly text?: string;
  }[];
  readonly note?: string;
}

/** A buyer or seller in an invoice response. */
export interface InvoiceResponseParty {
  readonly name: string;
  readonly endpoint: EInvoiceEndpoint;
}

/** What `toInvoiceResponse` writes. */
export interface InvoiceResponseOptions extends InvoiceResponseAnswer {
  /** The response's own id, unique for the sender. */
  readonly id: string;
  readonly issuedAt: Temporal.Instant;
  /** The invoice or credit note it answers, by the seller's number. */
  readonly invoice: {
    readonly id: string;
    /** Defaults to `Invoice`. */
    readonly type?: "Invoice" | "CreditNote";
    readonly issuedOn?: Temporal.PlainDate;
  };
  /** The buyer, who sends the response. */
  readonly sender: InvoiceResponseParty;
  /** The seller, who receives it. */
  readonly receiver: InvoiceResponseParty;
  /** When the code took effect, such as the day it was paid. */
  readonly effectiveOn?: Temporal.PlainDate;
}

/** A UBL ApplicationResponse as `toInvoiceResponse` writes it. */
export interface InvoiceResponseDocument {
  readonly type: "ApplicationResponse";
  readonly id: string;
  readonly xml: string;
}

/**
 * Why an answer breaks the rules of BIS Invoice Response 3, or `undefined`:
 * `CA`, `UQ` and `RE` need a reason (PEPPOL-T111-R001), and a partial payment
 * (`PPD`) belongs to `PD` (R005) and says what was paid (R004).
 */
export function invoiceResponseProblem(
  answer: InvoiceResponseAnswer,
): string | undefined {
  const reasons = answer.reasons ?? [];
  const partial = reasons.filter((reason) => reason.code === "PPD");

  if (reasons.length === 0 && ["CA", "UQ", "RE"].includes(answer.code)) {
    return `${answer.code} needs a reason (PEPPOL-T111-R001)`;
  }

  if (partial.length > 0 && answer.code !== "PD") {
    return "PPD is a reason of PD only (PEPPOL-T111-R005)";
  }

  return partial.some((reason) => (reason.text ?? "").trim() === "")
    ? "PPD needs a text that says what was paid (PEPPOL-T111-R004)"
    : undefined;
}

const responseParty = (name: string, party: InvoiceResponseParty): string =>
  el(name, [
    el("cbc:EndpointID", party.endpoint.id, {
      schemeID: party.endpoint.scheme,
    }),
    el("cac:PartyLegalEntity", [el("cbc:RegistrationName", party.name)]),
  ]);

const clarifications = (
  listID: string,
  values: readonly { readonly code: string; readonly text?: string }[] = [],
): string[] =>
  values.map((value) =>
    el("cac:Status", [
      el("cbc:StatusReasonCode", value.code, { listID }),
      el("cbc:StatusReason", value.text),
    ]),
  );

/**
 * Writes a Peppol BIS Invoice Response 3 as a UBL ApplicationResponse: the
 * buyer's answer to a received invoice. An answer the profile refuses throws a
 * `TypeError` (see `invoiceResponseProblem`).
 */
export function toInvoiceResponse(
  options: InvoiceResponseOptions,
): InvoiceResponseDocument {
  const problem = invoiceResponseProblem(options);

  if (problem !== undefined) {
    throw new TypeError(`toInvoiceResponse: ${problem}`);
  }

  const issued = options.issuedAt.toZonedDateTimeISO("UTC");
  const uri = "urn:oasis:names:specification:ubl:schema:xsd:";

  const body = [
    el("cbc:CustomizationID", INVOICE_RESPONSE_CUSTOMIZATION),
    el("cbc:ProfileID", INVOICE_RESPONSE_PROFILE),
    el("cbc:ID", options.id),
    el("cbc:IssueDate", issued.toPlainDate().toString()),
    el(
      "cbc:IssueTime",
      `${issued.toPlainTime().toString({ smallestUnit: "second" })}Z`,
    ),
    el("cbc:Note", options.note),
    responseParty("cac:SenderParty", options.sender),
    responseParty("cac:ReceiverParty", options.receiver),
    el("cac:DocumentResponse", [
      el("cac:Response", [
        el("cbc:ResponseCode", options.code),
        el("cbc:EffectiveDate", options.effectiveOn?.toString()),
        ...clarifications("OPStatusReason", options.reasons),
        ...clarifications("OPStatusAction", options.actions),
      ]),
      el("cac:DocumentReference", [
        el("cbc:ID", options.invoice.id),
        el("cbc:IssueDate", options.invoice.issuedOn?.toString()),
        el(
          "cbc:DocumentTypeCode",
          options.invoice.type === "CreditNote" ? "381" : "380",
        ),
      ]),
    ]),
  ].join("");

  return {
    type: "ApplicationResponse",
    id: options.id,
    xml: `<?xml version="1.0" encoding="UTF-8"?><ApplicationResponse xmlns="${uri}ApplicationResponse-2" xmlns:cac="${uri}CommonAggregateComponents-2" xmlns:cbc="${uri}CommonBasicComponents-2">${body}</ApplicationResponse>`,
  };
}

export interface ReadApplicationResponseOptions {
  /** The `fast-xml-parser` module, instead of loading it on first use. */
  readonly xmlParser?: XmlParserModule;
}

function endpointOf(party: unknown): EInvoiceEndpoint | undefined {
  const id = text(party, "EndpointID");
  const scheme = attribute(party, "EndpointID", "schemeID");

  return id === undefined || scheme === undefined ? undefined : { scheme, id };
}

function reasonsOf(response: unknown): InvoiceResponseReason[] {
  return children(response, "Status").flatMap((status) => {
    const code = text(status, "StatusReasonCode");
    const reason = text(status, "StatusReason");

    return code === undefined && reason === undefined
      ? []
      : [
          {
            ...(code === undefined ? {} : { code }),
            ...(reason === undefined ? {} : { text: reason }),
          },
        ];
  });
}

function instantOf(date: string | undefined, time: string | undefined) {
  if (date === undefined) {
    return;
  }

  const { Instant } = temporal();
  const clock = time ?? "00:00:00";
  const zoned = /(?:Z|[+-]\d{2}:\d{2})$/.test(clock) ? clock : `${clock}Z`;

  try {
    return Instant.from(`${date}T${zoned}`);
  } catch {
    return;
  }
}

/**
 * Reads a Peppol BIS Invoice Response 3 or Message Level Response (a UBL
 * ApplicationResponse) into its code, the invoice it answers and its reasons.
 * Loads `fast-xml-parser` on first use. A document without an
 * `ApplicationResponse` root, or with a code outside `INVOICE_RESPONSE_CODES`,
 * throws a `TypeError`.
 */
export async function parseApplicationResponse(
  xml: string,
  options: ReadApplicationResponseOptions = {},
): Promise<ApplicationResponse> {
  const parserModule =
    options.xmlParser ??
    (await getXmlParser(
      "parseApplicationResponse",
      ", or pass it as options.xmlParser",
    ));

  const parser = new parserModule.XMLParser({
    ignoreAttributes: false,
    attributeNamePrefix: "@",
    removeNSPrefix: true,
    parseTagValue: false,
    parseAttributeValue: false,
    processEntities: true,
  });

  const root = child(parser.parse(xml), "ApplicationResponse");

  if (root === undefined) {
    throw new TypeError(
      "parseApplicationResponse: the document is not a UBL ApplicationResponse",
    );
  }

  const documentResponse = child(root, "DocumentResponse");
  const response = child(documentResponse, "Response");
  const code = text(response, "ResponseCode");

  if (!isResponseCode(code)) {
    throw new TypeError(
      `parseApplicationResponse: ${JSON.stringify(code)} is not a response code (${CODES.join(", ")})`,
    );
  }

  const profile = text(root, "ProfileID") ?? "";

  const lineReasons = children(documentResponse, "LineResponse").flatMap(
    (line) => reasonsOf(child(line, "Response")),
  );

  const documentId = text(child(documentResponse, "DocumentReference"), "ID");
  const issuedAt = instantOf(text(root, "IssueDate"), text(root, "IssueTime"));
  const sender = endpointOf(child(root, "SenderParty"));
  const receiver = endpointOf(child(root, "ReceiverParty"));

  return {
    kind: /mlr/i.test(profile) ? "message_level_response" : "invoice_response",
    id: text(root, "ID") ?? "",
    code,
    ...(documentId === undefined ? {} : { documentId }),
    ...(issuedAt === undefined ? {} : { issuedAt }),
    ...(sender === undefined ? {} : { sender }),
    ...(receiver === undefined ? {} : { receiver }),
    reasons: [...reasonsOf(response), ...lineReasons],
  };
}

export const reasonText = (reasons: readonly InvoiceResponseReason[]): string =>
  reasons
    .map((reason) =>
      reason.code !== undefined && reason.text !== undefined
        ? `${reason.code}: ${reason.text}`
        : (reason.code ?? reason.text ?? ""),
    )
    .filter((value) => value !== "")
    .join("; ");

/**
 * What an invoice response moves a delivery to, for `applyEInvoiceStatus`:
 * `AP`, `CA` and `PD` are `approved`, `RE` is `rejected` with the reasons
 * joined, and `AB`, `IP` and `UQ` leave it `delivered`. A
 * `message_level_response` only says whether the access point could read the
 * document, so everything but its `RE` is `delivered`.
 */
export function invoiceResponseStatus(
  response: Pick<ApplicationResponse, "code" | "reasons"> &
    Partial<Pick<ApplicationResponse, "kind">>,
): { readonly state: EInvoiceNetworkState; readonly reason?: string } {
  if (response.kind === "message_level_response" && response.code !== "RE") {
    return { state: "delivered" };
  }

  switch (response.code) {
    case "AP":
    case "CA":
    case "PD": {
      return { state: "approved" };
    }

    case "RE": {
      const reason = reasonText(response.reasons);

      return reason === ""
        ? { state: "rejected" }
        : { state: "rejected", reason };
    }

    case "AB":
    case "IP":
    case "UQ": {
      return { state: "delivered" };
    }

    default: {
      const never: never = response.code;

      throw new RangeError(`unknown response code ${String(never)}`);
    }
  }
}

/** Where a document stands in its Peppol timeline. */
export type PeppolStage =
  | "received"
  | "in_process"
  | "under_query"
  | "accepted"
  | "conditionally_accepted"
  | "rejected"
  | "paid";

/** One thing that happened to a document, as `peppolTimeline` takes it. */
export type PeppolTimelineEvent =
  | {
      /** A delivery log state, such as `delivered` or `rejected`. */
      readonly source: "delivery";
      readonly state: EInvoiceNetworkState;
      readonly reason?: string;
      readonly at: Temporal.Instant;
    }
  | {
      readonly source: "mlr" | "invoice_response";
      readonly code: InvoiceResponseCode;
      readonly reasons?: readonly InvoiceResponseReason[];
      readonly at: Temporal.Instant;
    };

/** One step of the timeline. */
export interface PeppolTimelineStep {
  readonly stage: PeppolStage;
  readonly source: PeppolTimelineEvent["source"];
  readonly at: Temporal.Instant;
  /** Why it was rejected, for a `rejected` step. */
  readonly reason?: string;
  /** The response code, for a step from a response. */
  readonly code?: InvoiceResponseCode;
}

/** The steps of a document in time order and where it stands now. */
export interface PeppolTimeline {
  readonly steps: readonly PeppolTimelineStep[];
  /** The last stage; `paid` stays once reached. */
  readonly current: PeppolStage | undefined;
}

function stageOf(event: PeppolTimelineEvent): PeppolStage | undefined {
  if (event.source === "delivery") {
    switch (event.state) {
      case "delivered": {
        return "received";
      }

      case "approved": {
        return "accepted";
      }

      case "rejected": {
        return "rejected";
      }

      case "queued":
      case "pending": {
        return undefined;
      }

      default: {
        const never: never = event.state;

        throw new RangeError(`unknown state ${String(never)}`);
      }
    }
  }

  if (event.source === "mlr") {
    // The access point only says whether it could read the document.
    return event.code === "RE" ? "rejected" : "received";
  }

  switch (event.code) {
    case "AB": {
      return "received";
    }

    case "IP": {
      return "in_process";
    }

    case "UQ": {
      return "under_query";
    }

    case "CA": {
      return "conditionally_accepted";
    }

    case "AP": {
      return "accepted";
    }

    case "RE": {
      return "rejected";
    }

    case "PD": {
      return "paid";
    }

    default: {
      const never: never = event.code;

      throw new RangeError(`unknown response code ${String(never)}`);
    }
  }
}

/**
 * Builds the timeline of one invoice from its delivery log states, Message
 * Level Responses and Invoice Responses: received, in process, under query,
 * accepted, rejected with its reason, and paid. Steps are in time order (equal
 * times keep their input order). A `queued` or `pending` delivery is not a
 * step, because the buyer has not got the document yet.
 */
export function peppolTimeline(
  events: readonly PeppolTimelineEvent[],
): PeppolTimeline {
  const steps: PeppolTimelineStep[] = [];

  const ordered = events
    .map((event, index) => ({ event, index }))
    .toSorted(
      (a, b) =>
        a.event.at.epochMilliseconds - b.event.at.epochMilliseconds ||
        a.index - b.index,
    );

  for (const { event } of ordered) {
    const stage = stageOf(event);

    if (stage === undefined) {
      continue;
    }

    const reason =
      stage === "rejected"
        ? event.source === "delivery"
          ? event.reason
          : reasonText(event.reasons ?? [])
        : undefined;

    steps.push({
      stage,
      source: event.source,
      at: event.at,
      ...(reason === undefined || reason === "" ? {} : { reason }),
      ...(event.source === "delivery" ? {} : { code: event.code }),
    });
  }

  const paid = steps.some((step) => step.stage === "paid");

  return { steps, current: paid ? "paid" : steps.at(-1)?.stage };
}
