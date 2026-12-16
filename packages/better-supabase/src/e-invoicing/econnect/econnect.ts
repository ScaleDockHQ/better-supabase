import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type {
  EInvoiceChannel,
  EInvoiceContext,
  EInvoiceDocument,
  EInvoiceReceived,
  EInvoiceRegistration,
  EInvoiceSent,
  EInvoiceStatus,
  EInvoiceWebhookEvent,
  EInvoiceWebhookRequest,
} from "../channel.ts";
import type { EInvoiceEndpoint } from "../party.ts";
import type { InvoiceResponseCode } from "../response-codes.ts";
import type { EInvoiceAssertion, EInvoiceValidation } from "../validate.ts";

import { eInvoiceResponseState } from "../../blocks/invoices/e-delivery-states.ts";
import { isRecord } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { hmacHex, timingSafeEqual } from "../../core/hmac.ts";
import { err, ok } from "../../core/result.ts";
import { invoiceResponseStatus, isResponseCode } from "../response-codes.ts";

/** The channel key `econnectChannel` logs deliveries under. */
export const ECONNECT_CHANNEL = "econnect";

/**
 * The hosts of the eConnect Procurement Service Bus (PSB) and its identity
 * server: `acceptance` is the sandbox on the Peppol test network.
 */
export const ECONNECT_HOSTS = {
  acceptance: {
    psb: "https://accp-psb.econnect.eu",
    identity: "https://accp-identity.econnect.eu",
  },
  production: {
    psb: "https://psb.econnect.eu",
    identity: "https://identity.econnect.eu",
  },
} as const;

export interface EconnectChannelOptions {
  /** The OAuth2 client id of the PSB API client (scope `ap`). */
  readonly clientId: string;
  readonly clientSecret: string;
  /** Defaults to `acceptance`, the sandbox. */
  readonly environment?: keyof typeof ECONNECT_HOSTS;
  /** Override the PSB and identity hosts, such as for a recorded fake. */
  readonly hosts?: { readonly psb: string; readonly identity: string };
  /**
   * The webhook `secret` of each hook (`POST /api/v1/hook`); several while you
   * rotate. Without it `webhook` refuses every request.
   */
  readonly webhookSecret?: string | readonly string[] | undefined;
  /** Seconds a webhook's `sentOn` may be old. Defaults to 300, as eConnect asks. */
  readonly webhookTolerance?: number;
  /**
   * The eConnect party a call acts for: the participant id of the organization
   * or legal entity, as `scheme:id`. Defaults to the seller's endpoint the
   * block hands `send`; `status`, `receive` and `validate` have none, so pass
   * it for them.
   */
  readonly partyId?:
    | ((context: EInvoiceContext) => string | Promise<string>)
    | undefined;
  /** Defaults to the global `fetch`. */
  readonly fetch?: typeof fetch;
  readonly now?: () => number;
}

/** `scheme:id`, the way eConnect and the Peppol directory write participant ids. */
export const participantId = (endpoint: EInvoiceEndpoint): string =>
  `${endpoint.scheme}:${endpoint.id}`;

/** A `scheme:id` participant id as an endpoint, or `undefined`. */
export function endpointOfParticipant(
  value: unknown,
): EInvoiceEndpoint | undefined {
  if (typeof value !== "string") {
    return undefined;
  }

  const match = /^(?:iso6523-actorid-upis::)?(\d{4}):(.+)$/.exec(value.trim());

  const scheme = match?.[1];
  const id = match?.[2];

  return scheme === undefined || id === undefined ? undefined : { scheme, id };
}

/** The root element and document number (BT-1) of a UBL document. */
export function ublDocumentOf(xml: string): Omit<EInvoiceDocument, "xml"> {
  const root = /<(?:[\w-]+:)?(Invoice|CreditNote)[\s>]/.exec(xml)?.[1];

  const id = /<(?:[\w-]+:)?ID(?:\s[^<>]*)?>([^<]+)<\/(?:[\w-]+:)?ID>/.exec(
    xml,
  )?.[1];

  return {
    type: root === "CreditNote" ? "CreditNote" : "Invoice",
    id: id?.trim() ?? "",
  };
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim() !== "" ? value.trim() : undefined;

/** The status words of a PSB status answer, mapped to the log's states. */
function statusOf(value: unknown): EInvoiceStatus {
  const row = isRecord(value) ? value : {};

  const word = (
    text(row["status"]) ??
    text(row["state"]) ??
    text(row["topic"]) ??
    (typeof value === "string" ? value : "")
  ).toLowerCase();

  const reason = text(row["message"]) ?? text(row["reason"]);
  const withReason = reason === undefined ? {} : { reason };

  if (/error|reject|fail/.test(word)) {
    return { state: "rejected", ...withReason };
  }

  if (/retry|pending|queue|progress/.test(word)) {
    return { state: "pending" };
  }

  if (/sent|deliver|success|done/.test(word)) {
    return { state: "delivered" };
  }

  return { state: "pending" };
}

function responseCodeOf(details: unknown): InvoiceResponseCode | undefined {
  if (!isRecord(details)) {
    return undefined;
  }

  const code = (
    text(details["status"]) ??
    text(details["responseCode"]) ??
    text(details["statusCode"])
  )?.toUpperCase();

  return isResponseCode(code) ? code : undefined;
}

/** Codes with their texts, the way the PSB takes reasons and actions. */
const codeTexts = (
  values: readonly { readonly code: string; readonly text?: string }[] = [],
): Record<string, string> =>
  Object.fromEntries(
    values.map(({ code, text: label }) => [code, label ?? ""]),
  );

/** The events one eConnect hook payload reports. */
export function econnectWebhookEvents(
  payload: unknown,
): EInvoiceWebhookEvent[] {
  if (!isRecord(payload)) {
    return [];
  }

  const topic = text(payload["topic"]) ?? "unknown";
  const documentId = text(payload["documentId"]);
  const original = text(payload["refToDocumentId"]) ?? documentId;
  const message = text(payload["message"]);
  const reason = message === undefined ? {} : { reason: message };

  if (documentId === undefined || original === undefined) {
    return [{ kind: "ignored", topic }];
  }

  switch (topic) {
    case "InvoiceSent": {
      return [{ kind: "status", messageId: documentId, state: "delivered" }];
    }

    case "InvoiceSentRetry": {
      return [{ kind: "status", messageId: documentId, state: "pending" }];
    }

    case "InvoiceSentError": {
      return [
        { kind: "status", messageId: documentId, state: "rejected", ...reason },
      ];
    }

    case "InvoiceResponseReceived":
    case "MessageLevelStatusReceived": {
      const code = responseCodeOf(payload["details"]);

      const response = topic === "InvoiceResponseReceived";

      // An access point that only acknowledges says nothing new.
      if (
        code === undefined ||
        (!response && eInvoiceResponseState(code) === undefined)
      ) {
        return [{ kind: "ignored", topic }];
      }

      const { state } = invoiceResponseStatus({
        kind: response ? "invoice_response" : "message_level_response",
        code,
        reasons: [],
      });

      return [
        {
          kind: "status",
          messageId: original,
          state,
          ...(state === "rejected" || response ? reason : {}),
          ...(response ? { responseCode: code } : {}),
        },
      ];
    }

    case "InvoiceReceived": {
      const receiver = endpointOfParticipant(payload["partyId"]);

      return [
        {
          kind: "received",
          messageId: documentId,
          ...(receiver === undefined ? {} : { receiver }),
        },
      ];
    }

    default: {
      return [{ kind: "ignored", topic }];
    }
  }
}

const unauthorized = (message: string, code: string): DbError => ({
  ...dbError("unauthorized", message, { code }),
  status: 401,
});

/**
 * Verifies an eConnect hook: the `X-EConnect-Signature` header is `sha256=` and
 * the hex HMAC-SHA-256 of the raw body, keyed with the hook's secret, and
 * `sentOn` is at most `tolerance` seconds old. Returns the parsed payload.
 */
export async function verifyEconnectWebhook(
  request: EInvoiceWebhookRequest,
  secret: string | readonly string[],
  options: { readonly tolerance?: number; readonly now?: () => number } = {},
): Promise<Result<unknown>> {
  const header = request.headers.get("x-econnect-signature") ?? "";
  const given = header.replace(/^sha256=/i, "").toLowerCase();
  const secrets = typeof secret === "string" ? [secret] : secret;

  if (given === "" || secrets.length === 0) {
    return err(
      unauthorized("The webhook has no signature", "WEBHOOK_SIGNATURE_MISSING"),
    );
  }

  let matched = false;

  for (const candidate of secrets) {
    const expected = await hmacHex(candidate, request.body);

    if (timingSafeEqual(expected, given)) {
      matched = true;
    }
  }

  if (!matched) {
    return err(
      unauthorized("The webhook signature doesn't match", "WEBHOOK_SIGNATURE"),
    );
  }

  let payload: unknown;

  try {
    payload = JSON.parse(request.body);
  } catch {
    return err({
      ...dbError("invalid_input", "The webhook body is not JSON", {
        code: "WEBHOOK_BODY",
      }),
      status: 400,
    });
  }

  const sentOn = isRecord(payload) ? text(payload["sentOn"]) : undefined;
  const sentAt = sentOn === undefined ? Number.NaN : Date.parse(sentOn);
  const now = options.now?.() ?? Date.now();
  const tolerance = (options.tolerance ?? 300) * 1000;

  if (!Number.isFinite(sentAt) || Math.abs(now - sentAt) > tolerance) {
    return err(
      unauthorized(
        "The webhook's sentOn is missing or outside the tolerance",
        "WEBHOOK_TIMESTAMP",
      ),
    );
  }

  return ok(payload);
}

/** Maps a PSB validation answer to the validator's findings. */
export function econnectValidation(value: unknown): EInvoiceValidation {
  const row = isRecord(value) ? value : {};
  const raw = Array.isArray(row["assertions"]) ? row["assertions"] : [];
  const assertions: EInvoiceAssertion[] = [];

  for (const item of raw) {
    if (!isRecord(item)) {
      continue;
    }

    const flag = text(item["flag"])?.toLowerCase();

    if (flag !== "error" && flag !== "warning" && flag !== "fatal") {
      continue;
    }

    const message = text(item["text"]) ?? "";

    const rule =
      /\[([A-Z][A-Z0-9]*(?:-[A-Z0-9]+)+)\]/.exec(message)?.[1] ??
      text(item["artifact"]) ??
      "access-point";

    assertions.push({
      rule,
      flag: flag === "warning" ? "warning" : "fatal",
      message,
      source: "access-point",
    });
  }

  return {
    valid:
      row["isValid"] === true &&
      assertions.every((assertion) => assertion.flag !== "fatal"),
    assertions,
    validator: ECONNECT_CHANNEL,
  };
}

/**
 * An `EInvoiceChannel` over the eConnect PSB, a Dutch Peppol access point and
 * SMP with a public acceptance sandbox (ADR 1336). It sends with
 * `salesInvoice/send`, checks the buyer with `peppol/deliveryOption`, polls and
 * downloads received documents, answers them with
 * `purchaseInvoice/{id}/response`, validates with `generic/validate`, registers
 * parties at its SMP with `peppol/config/party`, and verifies its HMAC-signed
 * hooks. Request and response shapes follow eConnect's public documentation;
 * run the live sandbox suite before you rely on a change.
 */
export function econnectChannel(
  options: EconnectChannelOptions,
): EInvoiceChannel {
  const hosts =
    options.hosts ?? ECONNECT_HOSTS[options.environment ?? "acceptance"];

  const fetcher = options.fetch ?? globalThis.fetch.bind(globalThis);
  const now = options.now ?? Date.now;
  let token: { value: string; until: number } | undefined;

  async function accessToken(signal?: AbortSignal): Promise<string> {
    if (token !== undefined && token.until > now()) {
      return token.value;
    }

    const response = await fetcher(`${hosts.identity}/connect/token`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "client_credentials",
        client_id: options.clientId,
        client_secret: options.clientSecret,
        scope: "ap",
      }).toString(),
      ...(signal ? { signal } : {}),
    });

    const body: unknown = await response.json().catch(() => undefined);
    const value = isRecord(body) ? text(body["access_token"]) : undefined;

    if (!response.ok || value === undefined) {
      throw new Error(
        `eConnect: the identity server refused the client credentials (HTTP ${response.status})`,
      );
    }

    const expiresIn =
      isRecord(body) && typeof body["expires_in"] === "number"
        ? body["expires_in"]
        : 3600;

    token = { value, until: now() + Math.max(expiresIn - 60, 0) * 1000 };

    return value;
  }

  async function request(
    path: string,
    init: {
      readonly method?: string;
      readonly body?: string;
      readonly contentType?: string;
      readonly headers?: Readonly<Record<string, string>>;
      readonly signal?: AbortSignal | undefined;
    } = {},
  ): Promise<Response> {
    const headers = new Headers(init.headers);
    headers.set("authorization", `Bearer ${await accessToken(init.signal)}`);

    if (init.contentType !== undefined) {
      headers.set("content-type", init.contentType);
    }

    return fetcher(`${hosts.psb}${path}`, {
      method: init.method ?? "GET",
      headers,
      ...(init.body === undefined ? {} : { body: init.body }),
      ...(init.signal ? { signal: init.signal } : {}),
    });
  }

  async function failure(response: Response, what: string): Promise<Error> {
    const detail = (await response.text().catch(() => "")).slice(0, 500);

    return new Error(
      `eConnect: ${what} failed with HTTP ${response.status}${detail === "" ? "" : `: ${detail}`}`,
    );
  }

  async function partyOf(context: EInvoiceContext): Promise<string> {
    if (options.partyId !== undefined) {
      return options.partyId(context);
    }

    const seller = context.endpoints?.seller;

    if (seller === undefined) {
      throw new TypeError(
        "econnectChannel: pass options.partyId, the eConnect party the call acts for",
      );
    }

    return participantId(seller);
  }

  const party = async (context: EInvoiceContext): Promise<string> =>
    encodeURIComponent(await partyOf(context));

  async function readJson(response: Response): Promise<unknown> {
    const body = await response.text();

    try {
      return JSON.parse(body);
    } catch {
      return body;
    }
  }

  async function download(
    partyPath: string,
    messageId: string,
    signal?: AbortSignal,
  ): Promise<EInvoiceReceived> {
    const response = await request(
      `/api/v1/${partyPath}/purchaseInvoice/${encodeURIComponent(messageId)}/download`,
      { signal },
    );

    if (!response.ok) {
      throw await failure(response, `downloading ${messageId}`);
    }

    const xml = await response.text();

    return { ...ublDocumentOf(xml), xml, messageId };
  }

  async function upload(
    path: string,
    xml: string,
    what: string,
    signal?: AbortSignal,
  ): Promise<EInvoiceSent> {
    const documentId = crypto.randomUUID();

    const response = await request(path, {
      method: "POST",
      body: xml,
      contentType: "application/xml",
      headers: { "x-econnect-documentid": documentId },
      signal,
    });

    if (!response.ok) {
      throw await failure(response, `sending ${what}`);
    }

    const body = await readJson(response);

    const messageId =
      (isRecord(body)
        ? (text(body["documentId"]) ?? text(body["id"]))
        : text(body)) ?? documentId;

    return { messageId, state: "queued" };
  }

  const secrets =
    options.webhookSecret === undefined
      ? []
      : typeof options.webhookSecret === "string"
        ? [options.webhookSecret]
        : options.webhookSecret;

  return {
    apiVersion: 1,
    key: ECONNECT_CHANNEL,
    async send(document, context) {
      return upload(
        `/api/v1/${await party(context)}/salesInvoice/send`,
        document.xml,
        "the invoice",
        context.signal,
      );
    },
    async sendDocument(document, context) {
      const sender =
        options.partyId === undefined
          ? participantId(context.sender)
          : await options.partyId(context);

      const query = new URLSearchParams({
        receiverId: participantId(context.recipient),
      });

      return upload(
        `/api/v1/${encodeURIComponent(sender)}/generic/send?${query.toString()}`,
        document.xml,
        `the ${document.type}`,
        context.signal,
      );
    },
    async status(messageId, context) {
      const response = await request(
        `/api/v1/${await party(context)}/salesInvoice/${encodeURIComponent(messageId)}/status`,
        { signal: context.signal },
      );

      if (!response.ok) {
        throw await failure(response, `the status of ${messageId}`);
      }

      return statusOf(await readJson(response));
    },
    async receive(context) {
      const partyPath = await party(context);
      let ids = context.messageIds;

      if (ids === undefined) {
        const response = await request(`/api/v1/${partyPath}/purchaseInvoice`, {
          signal: context.signal,
        });

        if (!response.ok) {
          throw await failure(response, "listing purchase invoices");
        }

        const body = await readJson(response);

        const items = Array.isArray(body)
          ? body
          : isRecord(body) && Array.isArray(body["items"])
            ? body["items"]
            : [];

        ids = items
          .map((item) =>
            isRecord(item)
              ? (text(item["documentId"]) ?? text(item["id"]))
              : text(item),
          )
          .filter((id): id is string => id !== undefined);
      }

      const received: EInvoiceReceived[] = [];

      for (const id of ids) {
        received.push(await download(partyPath, id, context.signal));
      }

      return received;
    },
    async lookup(endpoint, context) {
      const query = new URLSearchParams({
        partyIds: participantId(endpoint),
        documentFamily: "Invoice",
        isCredit: "false",
      });

      const response = await request(
        `/api/v1/peppol/deliveryOption?${query.toString()}`,
        { signal: context.signal },
      );

      if (response.status === 404 || response.status === 204) {
        return false;
      }

      if (!response.ok) {
        throw await failure(response, "the participant lookup");
      }

      const body = await readJson(response);

      return Array.isArray(body) ? body.length > 0 : isRecord(body);
    },
    async respond(answer, context) {
      const response = await request(
        `/api/v1/${await party(context)}/purchaseInvoice/${encodeURIComponent(context.messageId)}/response`,
        {
          method: "POST",
          body: JSON.stringify({
            status: answer.code,
            reasons: codeTexts(answer.reasons),
            actions: codeTexts(answer.actions),
            ...(answer.note === undefined ? {} : { note: answer.note }),
          }),
          contentType: "application/json",
          ...(context.responseId === undefined
            ? {}
            : { headers: { "x-econnect-documentid": context.responseId } }),
          signal: context.signal,
        },
      );

      // 409 says that eConnect has this document id, so an earlier try arrived.
      const repeated =
        response.status === 409 && context.responseId !== undefined;

      if (!response.ok && !repeated) {
        throw await failure(response, `responding to ${context.messageId}`);
      }
    },
    async validate(document, context) {
      const response = await request("/api/v1/generic/validate", {
        method: "POST",
        body: document.xml,
        contentType: "application/xml",
        headers: { "x-econnect-language": "en" },
        signal: context.signal,
      });

      if (!response.ok) {
        throw await failure(response, "validation");
      }

      return econnectValidation(await readJson(response));
    },
    async register(endpoint, context): Promise<EInvoiceRegistration> {
      if (context.role === "sender") {
        // Sending needs no SMP entry: the party only has to exist at eConnect.
        return { state: "sender" };
      }

      const body = {
        businessCard: {
          state: "on",
          ...(context.name === undefined
            ? {}
            : { names: { value: context.name, state: "on" } }),
          ...(context.country === undefined
            ? {}
            : { countryCode: { value: context.country, state: "on" } }),
        },
        capabilities: {
          invoices: { state: "on" },
          invoiceResponse: { state: "on" },
        },
      };

      const response = await request(
        `/api/v1/peppol/config/party/${encodeURIComponent(participantId(endpoint))}`,
        {
          method: "PUT",
          body: JSON.stringify(body),
          contentType: "application/json",
          signal: context.signal,
        },
      );

      if (response.status >= 400 && response.status < 500) {
        const detail = (await response.text().catch(() => "")).slice(0, 500);

        return {
          state: "rejected",
          reason: detail === "" ? `HTTP ${response.status}` : detail,
        };
      }

      if (!response.ok) {
        throw await failure(response, "the SMP registration");
      }

      return { state: "receiver" };
    },
    async registration(endpoint, context) {
      const response = await request(
        `/api/v1/peppol/config/party/${encodeURIComponent(participantId(endpoint))}`,
        { signal: context.signal },
      );

      if (response.status === 404) {
        return { state: "not_registered" };
      }

      if (!response.ok) {
        throw await failure(response, "the SMP registration");
      }

      return { state: "receiver" };
    },
    async webhook(webhookRequest) {
      const verified = await verifyEconnectWebhook(webhookRequest, secrets, {
        ...(options.webhookTolerance === undefined
          ? {}
          : { tolerance: options.webhookTolerance }),
        now,
      });

      return verified.ok ? ok(econnectWebhookEvents(verified.data)) : verified;
    },
  };
}
