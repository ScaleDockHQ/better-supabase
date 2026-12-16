import type { XmlParserModule } from "../core/xml.ts";
import type { EInvoiceNetworkState } from "./channel.ts";
import type { EInvoiceEndpoint } from "./party.ts";
import type {
  InvoiceResponseCode,
  InvoiceResponseReason,
  ApplicationResponse,
  InvoiceResponseParty,
  InvoiceResponseOptions,
  InvoiceResponseDocument,
} from "./response-codes.ts";

import { temporal } from "../core/temporal-required.ts";
import { el, getXmlParser } from "../core/xml.ts";
import {
  INVOICE_RESPONSE_CUSTOMIZATION,
  INVOICE_RESPONSE_PROFILE,
} from "./profiles.ts";
import {
  INVOICE_RESPONSE_CODES,
  isResponseCode,
  invoiceResponseProblem,
  reasonText,
} from "./response-codes.ts";
import { attribute, child, children, text } from "./ubl-tree.ts";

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
      `parseApplicationResponse: ${JSON.stringify(code)} is not a response code (${Object.keys(INVOICE_RESPONSE_CODES).join(", ")})`,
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
