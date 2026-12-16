import type { EInvoiceNetworkState } from "./channel.ts";
import type { EInvoiceEndpoint } from "./party.ts";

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
