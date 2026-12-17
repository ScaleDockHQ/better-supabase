import type { Invoice } from "../blocks/invoices/invoices.ts";
import type { Result } from "../core/result.ts";
import type { EInvoiceEndpoint } from "./party.ts";
import type {
  InvoiceResponseAnswer,
  InvoiceResponseCode,
  InvoiceResponseDocument,
} from "./response-codes.ts";
import type { EInvoiceValidation } from "./validate.ts";

import { portOf } from "../core/block-helpers.ts";

/** A UBL document as `toUbl` writes it or a channel receives it. */
export interface EInvoiceDocument {
  /** `Invoice` or `CreditNote`, the document's root element. */
  readonly type: "Invoice" | "CreditNote";
  /** The document number (BT-1). */
  readonly id: string;
  readonly xml: string;
}

/**
 * An ordering or fulfilment document, as `toUblOrder`, `toUblOrderResponse`,
 * `toUblDespatchAdvice` and `toUblCatalogue` write it.
 */
export interface EInvoiceTradeDocument {
  /** The document's root element. */
  readonly type: "Order" | "OrderResponse" | "DespatchAdvice" | "Catalogue";
  /** The document's own number. */
  readonly id: string;
  readonly xml: string;
}

/** What a format and a channel get next to the invoice. */
export interface EInvoiceContext {
  readonly organizationId: string;
  readonly signal?: AbortSignal;
  /**
   * The participant ids stored for the invoice's seller (its legal entity or
   * the organization) and buyer (its company), when `sendEInvoice` renders.
   */
  readonly endpoints?: {
    readonly seller?: EInvoiceEndpoint;
    readonly buyer?: EInvoiceEndpoint;
  };
  /**
   * For `receive`: fetch only these documents, such as the one a webhook
   * announced, instead of listing what waits.
   */
  readonly messageIds?: readonly string[];
}

/**
 * Renders an issued invoice or credit note as an e-invoice document. Versioned:
 * a breaking change ships a new `apiVersion`. `peppolBis3Format` is the one
 * better-supabase ships.
 */
export interface EInvoiceFormat {
  readonly apiVersion: 1;
  /** The format's name, such as `peppol-bis-3`. */
  readonly key: string;
  render(
    invoice: Invoice,
    context: EInvoiceContext,
  ): EInvoiceDocument | Promise<EInvoiceDocument>;
}

/** What `send` gets next to the document. */
export interface EInvoiceSendContext extends EInvoiceContext {
  /** The buyer's participant id the access point delivers to. */
  readonly recipient: EInvoiceEndpoint;
  readonly invoice: Invoice;
}

/** What `sendDocument` gets next to the document. */
export interface EInvoiceTradeContext extends EInvoiceContext {
  /** The participant id of the party that sends the document. */
  readonly sender: EInvoiceEndpoint;
  /** The participant id the access point delivers to. */
  readonly recipient: EInvoiceEndpoint;
}

/** What a channel reports after it accepted a document. */
export interface EInvoiceSent {
  /** The channel's id for the transmission, to look it up later. */
  readonly messageId: string;
  readonly acceptedAt?: Temporal.Instant;
  /**
   * Where the document stands once accepted, when the channel already knows:
   * `pending` once it went out to the receiver's access point. Defaults to
   * `queued`.
   */
  readonly state?: "queued" | "pending" | "delivered";
}

/** What a channel reports a sent e-invoice moved to. */
export type EInvoiceNetworkState =
  | "queued"
  | "pending"
  | "delivered"
  | "approved"
  | "rejected";

/** Where a sent e-invoice stands at the network. */
export interface EInvoiceStatus {
  /**
   * `queued` (the access point holds it), `pending` (sent, waiting for the
   * receiver's access point), `delivered`, or `approved` and `rejected` from
   * the buyer's invoice response. `rejected` also reports a send that failed.
   */
  readonly state: EInvoiceNetworkState;
  /** Why the network or the buyer rejected it. */
  readonly reason?: string;
}

/** What a participant may do on the network, for `register`. */
export type EInvoiceRegistrationRole = "sender" | "receiver";

/**
 * Where a participant stands at an access point's SMP: `not_registered`,
 * `sender` (may send, not in the SMP), `smp_registration` (requested, waiting
 * for the SMP or a verification), `receiver` (in the SMP, receives documents)
 * or `rejected`.
 */
export type EInvoiceRegistrationState =
  | "not_registered"
  | "sender"
  | "smp_registration"
  | "receiver"
  | "rejected";

export interface EInvoiceRegistration {
  readonly state: EInvoiceRegistrationState;
  /** Why the access point refused it, or what it waits for. */
  readonly reason?: string;
}

/** What `register` gets next to the participant id. */
export interface EInvoiceRegisterContext extends EInvoiceContext {
  readonly role: EInvoiceRegistrationRole;
  /** The name published in the Peppol Directory business card. */
  readonly name?: string;
  /** ISO 3166-1 alpha-2, such as `NL`. */
  readonly country?: string;
}

/** One thing a verified access point webhook reports. */
export type EInvoiceWebhookEvent =
  | {
      /** A sent document moved on. */
      readonly kind: "status";
      readonly messageId: string;
      readonly state: EInvoiceNetworkState;
      readonly reason?: string;
      /** The buyer's response code, when an invoice response reported it. */
      readonly responseCode?: InvoiceResponseCode;
    }
  | {
      /** A document arrived for `receiver`; fetch it with `receive`. */
      readonly kind: "received";
      readonly messageId: string;
      readonly receiver?: EInvoiceEndpoint;
    }
  | {
      /** A participant's SMP registration changed. */
      readonly kind: "registration";
      readonly participant: EInvoiceEndpoint;
      readonly registration: EInvoiceRegistration;
    }
  | {
      /** Verified, but nothing the block records, such as a retry notice. */
      readonly kind: "ignored";
      readonly topic: string;
    };

/** A webhook request as a channel verifies it: the raw body and its headers. */
export interface EInvoiceWebhookRequest {
  readonly headers: Headers;
  readonly body: string;
}

/** A document a channel delivered to the app. */
export interface EInvoiceReceived extends EInvoiceDocument {
  readonly messageId: string;
  readonly sender?: EInvoiceEndpoint;
}

/** What `respond` gets next to the buyer's answer. */
export interface EInvoiceRespondContext extends EInvoiceContext {
  /** The channel's id of the received document the answer is about. */
  readonly messageId: string;
  /**
   * A UUID of this answer, the same when a failed send is tried again. Pass it
   * to the access point as the idempotency id, so the seller gets the answer
   * once.
   */
  readonly responseId?: string;
  /**
   * The answer as a UBL document (`toInvoiceResponse`), for an access point
   * that takes the document instead of the code and its reasons.
   */
  readonly document?: InvoiceResponseDocument;
}

/**
 * Sends UBL documents over a network such as Peppol, through an access point
 * the app picks. `econnectChannel` from `better-supabase/e-invoicing/econnect`
 * is the one better-supabase ships; implement others over `fetch`. Every method
 * but `send` is optional, and a later one joins as optional, so `apiVersion`
 * stays 1.
 */
export interface EInvoiceChannel {
  readonly apiVersion: 1;
  /** Identifies the channel in logs and deliveries, such as `"storecove"`. */
  readonly key: string;
  send(
    document: EInvoiceDocument,
    context: EInvoiceSendContext,
  ): Promise<EInvoiceSent>;
  /**
   * Sends an order, an order response, a despatch advice or a catalogue, when
   * the access point carries them. They have no invoice, so they don't go
   * through `send`, which keeps its meaning for a channel that only knows
   * invoices.
   */
  sendDocument?(
    document: EInvoiceTradeDocument,
    context: EInvoiceTradeContext,
  ): Promise<EInvoiceSent>;
  /** What the network says about a sent document, when it can be asked. */
  status?(messageId: string, context: EInvoiceContext): Promise<EInvoiceStatus>;
  /** Documents waiting for the app, when the access point delivers by polling. */
  receive?(context: EInvoiceContext): Promise<readonly EInvoiceReceived[]>;
  /**
   * Whether the participant can receive the document type, from the Peppol
   * directory (an SMP lookup). Checked before `send` when present.
   */
  lookup?(
    endpoint: EInvoiceEndpoint,
    context: EInvoiceContext,
  ): Promise<boolean>;
  /**
   * Sends the seller of a received document the app's invoice response: under
   * query, accepted, rejected with reasons, or paid.
   */
  respond?(
    answer: InvoiceResponseAnswer,
    context: EInvoiceRespondContext,
  ): Promise<void>;
  /** Checks a document with the access point's own validator. */
  validate?(
    document: EInvoiceDocument,
    context: EInvoiceContext,
  ): Promise<EInvoiceValidation>;
  /** Registers a participant at the access point's SMP, or updates it. */
  register?(
    endpoint: EInvoiceEndpoint,
    context: EInvoiceRegisterContext,
  ): Promise<EInvoiceRegistration>;
  /** Where a participant stands at the access point's SMP. */
  registration?(
    endpoint: EInvoiceEndpoint,
    context: EInvoiceContext,
  ): Promise<EInvoiceRegistration>;
  /**
   * Verifies a webhook's signature and reads what it reports. An error result
   * (a bad signature, a stale timestamp) answers the request with its status.
   */
  webhook?(
    request: EInvoiceWebhookRequest,
  ): Promise<Result<readonly EInvoiceWebhookEvent[]>>;
}

/** Checks a format's contract version before the app uses it. */
export function eInvoiceFormatOf(format: EInvoiceFormat): EInvoiceFormat {
  portOf(`e-invoice format "${format.key}"`, "e-invoice format", format);

  return format;
}

/** Checks a channel's contract version before the app uses it. */
export function eInvoiceChannelOf(channel: EInvoiceChannel): EInvoiceChannel {
  portOf(`e-invoice channel "${channel.key}"`, "e-invoice channel", channel);

  return channel;
}
