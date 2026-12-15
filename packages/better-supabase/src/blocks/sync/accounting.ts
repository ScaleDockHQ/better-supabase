import type { Result } from "../../core/result.ts";
import type {
  SyncConnectionInfo,
  SyncErrorKind,
  SyncProvider,
  SyncPullItem,
  SyncPullPage,
  SyncPullRequest,
  SyncPushRequest,
  SyncPushResult,
} from "./provider.ts";

import { dbError } from "../../core/errors.ts";
import { err, ok } from "../../core/result.ts";
import { SyncProviderError } from "./provider.ts";

/**
 * The version of the accounting payloads below. A breaking change to a payload
 * ships as a new version, the way `SyncProvider` ships `apiVersion`.
 */
export const ACCOUNTING_PAYLOAD_VERSION = 1;

/** The entities an accounting adapter takes on `push`. */
export const ACCOUNTING_ENTITIES = ["contact", "invoice", "posting"] as const;

export type AccountingEntity = (typeof ACCOUNTING_ENTITIES)[number];

/** The pull stream that reports invoice payment status. */
export const ACCOUNTING_PAYMENT_STREAM = "payments";

/** The entity of the items the `payments` stream returns. */
export const ACCOUNTING_PAYMENT_ENTITY = "payment_status";

/** Whether `value` is an entity an accounting adapter pushes. */
export function isAccountingEntity(value: string): value is AccountingEntity {
  return ACCOUNTING_ENTITIES.some((entity) => entity === value);
}

export interface AccountingAddress {
  readonly street?: string;
  readonly postalCode?: string;
  readonly city?: string;
  /** ISO 3166-1 alpha-2, such as `NL`. */
  readonly country?: string;
}

/** The `contact` payload: a customer or supplier. */
export interface AccountingContact {
  readonly name: string;
  /** Your own customer number. */
  readonly reference?: string;
  readonly email?: string;
  readonly phone?: string;
  /** The VAT number, such as `NL123456789B01`. */
  readonly vatNumber?: string;
  /** The Dutch Chamber of Commerce number. */
  readonly cocNumber?: string;
  readonly iban?: string;
  readonly address?: AccountingAddress;
}

export interface AccountingInvoiceLine {
  readonly description: string;
  /** A decimal string, such as `2` or `1.5`. */
  readonly quantity: string;
  /** The price of one unit without tax, a decimal string such as `12.50`. */
  readonly unitPrice: string;
  /** The tax rate in percent, a decimal string such as `21`. */
  readonly taxRate: string;
  /** Your ledger account code. The connection's `ledgerAccounts` maps it. */
  readonly ledgerAccount?: string;
}

/**
 * The `invoice` payload: a sales invoice. `contactRemoteId` is the remote id of
 * the contact, so push the contact first; the id map holds it.
 */
export interface AccountingInvoice {
  readonly number: string;
  readonly contactRemoteId: string;
  /** `YYYY-MM-DD`. */
  readonly issueDate: string;
  /** `YYYY-MM-DD`. */
  readonly dueDate: string;
  /** ISO 4217, such as `EUR`. */
  readonly currency: string;
  readonly reference?: string;
  readonly lines: readonly AccountingInvoiceLine[];
}

export interface AccountingPostingLine {
  /** Your ledger account code. The connection's `ledgerAccounts` maps it. */
  readonly account: string;
  /** A decimal string; set one of `debit` and `credit`. */
  readonly debit?: string;
  readonly credit?: string;
  readonly description?: string;
}

/** The `posting` payload: a balanced journal entry. */
export interface AccountingPosting {
  /** `YYYY-MM-DD`. */
  readonly date: string;
  readonly description: string;
  readonly currency: string;
  readonly reference?: string;
  readonly lines: readonly AccountingPostingLine[];
}

export type AccountingPaymentState =
  | "open"
  | "partially_paid"
  | "paid"
  | "void";

/** The `data` of a `payment_status` item the `payments` stream returns. */
export interface AccountingPaymentStatus {
  /** The remote id of the invoice, which the id map links to the local one. */
  readonly invoiceRemoteId: string;
  readonly state: AccountingPaymentState;
  /** What was paid so far, a decimal string. */
  readonly paid: string;
  /**
   * What is still owed, a decimal string, for a provider that reports open
   * items instead of payments.
   */
  readonly outstanding?: string;
  readonly currency: string;
  /** `YYYY-MM-DD`, the day of the last payment. */
  readonly paidOn?: string;
}

const invalid = (message: string): Result<never> =>
  err(
    dbError("invalid_input", message, {
      hint: "SYNC_ACCOUNTING_PAYLOAD_INVALID",
    }),
  );

type Fields = Readonly<Record<string, unknown>>;

function fieldsOf(value: unknown): Fields | undefined {
  return typeof value === "object" && value !== null && !Array.isArray(value)
    ? { ...value }
    : undefined;
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim().length > 0 ? value : undefined;

const DECIMAL = /^-?\d+(\.\d+)?$/u;
const DAY = /^\d{4}-\d{2}-\d{2}$/u;
const CURRENCY = /^[A-Z]{3}$/u;

const decimal = (value: unknown): string | undefined => {
  const raw = typeof value === "number" ? String(value) : value;

  return typeof raw === "string" && DECIMAL.test(raw) ? raw : undefined;
};

const day = (value: unknown): string | undefined =>
  typeof value === "string" && DAY.test(value) ? value : undefined;

/** Copies the optional text fields that are set. */
function optionalText(
  fields: Fields,
  keys: readonly string[],
): Record<string, string> {
  const out: Record<string, string> = {};

  for (const key of keys) {
    const value = text(fields[key]);

    if (value !== undefined) {
      out[key] = value;
    }
  }

  return out;
}

/** Reads a `contact` payload, `invalid_input` when `name` is missing. */
export function parseAccountingContact(
  payload: unknown,
): Result<AccountingContact> {
  const fields = fieldsOf(payload);
  const name = text(fields?.["name"]);

  if (fields === undefined || name === undefined) {
    return invalid("A contact needs a name");
  }

  const address = fieldsOf(fields["address"]);

  return ok({
    name,
    ...optionalText(fields, [
      "reference",
      "email",
      "phone",
      "vatNumber",
      "cocNumber",
      "iban",
    ]),
    ...(address === undefined
      ? {}
      : {
          address: optionalText(address, [
            "street",
            "postalCode",
            "city",
            "country",
          ]),
        }),
  });
}

/** Reads an `invoice` payload and checks its dates, amounts and lines. */
export function parseAccountingInvoice(
  payload: unknown,
): Result<AccountingInvoice> {
  const fields = fieldsOf(payload);
  const number = text(fields?.["number"]);
  const contactRemoteId = text(fields?.["contactRemoteId"]);
  const issueDate = day(fields?.["issueDate"]);
  const dueDate = day(fields?.["dueDate"]);
  const currency = text(fields?.["currency"]);
  const rawLines: unknown = fields?.["lines"];

  if (
    fields === undefined ||
    number === undefined ||
    contactRemoteId === undefined ||
    issueDate === undefined ||
    dueDate === undefined ||
    currency === undefined ||
    !CURRENCY.test(currency)
  ) {
    return invalid(
      "An invoice needs number, contactRemoteId, issueDate, dueDate (YYYY-MM-DD) and an ISO currency",
    );
  }

  if (!Array.isArray(rawLines) || rawLines.length === 0) {
    return invalid("An invoice needs at least one line");
  }

  const lines: AccountingInvoiceLine[] = [];

  for (const raw of rawLines) {
    const item: unknown = raw;
    const line = fieldsOf(item);
    const description = text(line?.["description"]);
    const quantity = decimal(line?.["quantity"]);
    const unitPrice = decimal(line?.["unitPrice"]);
    const taxRate = decimal(line?.["taxRate"]);

    if (
      line === undefined ||
      description === undefined ||
      quantity === undefined ||
      unitPrice === undefined ||
      taxRate === undefined
    ) {
      return invalid(
        "An invoice line needs description, quantity, unitPrice and taxRate as decimals",
      );
    }

    lines.push({
      description,
      quantity,
      unitPrice,
      taxRate,
      ...optionalText(line, ["ledgerAccount"]),
    });
  }

  return ok({
    number,
    contactRemoteId,
    issueDate,
    dueDate,
    currency,
    ...optionalText(fields, ["reference"]),
    lines,
  });
}

/** Scales a decimal string to an integer with six decimals, for sums. */
function scaled(value: string): bigint {
  const negative = value.startsWith("-");
  const [whole = "0", fraction = ""] = value.replace("-", "").split(".");
  const digits = BigInt(`${whole}${fraction.padEnd(6, "0").slice(0, 6)}`);

  return negative ? -digits : digits;
}

/** Reads a `posting` payload and checks that debits equal credits. */
export function parseAccountingPosting(
  payload: unknown,
): Result<AccountingPosting> {
  const fields = fieldsOf(payload);
  const date = day(fields?.["date"]);
  const description = text(fields?.["description"]);
  const currency = text(fields?.["currency"]);
  const rawLines: unknown = fields?.["lines"];

  if (
    fields === undefined ||
    date === undefined ||
    description === undefined ||
    currency === undefined ||
    !CURRENCY.test(currency)
  ) {
    return invalid(
      "A posting needs date (YYYY-MM-DD), description and an ISO currency",
    );
  }

  if (!Array.isArray(rawLines) || rawLines.length < 2) {
    return invalid("A posting needs at least two lines");
  }

  const lines: AccountingPostingLine[] = [];
  let balance = 0n;

  for (const raw of rawLines) {
    const item: unknown = raw;
    const line = fieldsOf(item);
    const account = text(line?.["account"]);
    const debit = decimal(line?.["debit"]);
    const credit = decimal(line?.["credit"]);

    if (
      line === undefined ||
      account === undefined ||
      (debit === undefined) === (credit === undefined)
    ) {
      return invalid(
        "A posting line needs an account and exactly one of debit and credit",
      );
    }

    balance += debit === undefined ? -scaled(credit ?? "0") : scaled(debit);

    lines.push({
      account,
      ...(debit === undefined ? {} : { debit }),
      ...(credit === undefined ? {} : { credit }),
      ...optionalText(line, ["description"]),
    });
  }

  if (balance !== 0n) {
    return invalid("A posting must balance: debits must equal credits");
  }

  return ok({
    date,
    description,
    currency,
    ...optionalText(fields, ["reference"]),
    lines,
  });
}

/**
 * Maps your ledger account codes to the remote ledger ids, from the
 * connection's `settings.ledgerAccounts`. A code that is not mapped is absent.
 */
export function getLedgerAccounts(
  settings: Readonly<Record<string, unknown>>,
): Readonly<Record<string, string>> {
  const raw = fieldsOf(settings["ledgerAccounts"]) ?? {};
  const map: Record<string, string> = {};

  for (const [code, remote] of Object.entries(raw)) {
    const id = typeof remote === "number" ? String(remote) : text(remote);

    if (id !== undefined) {
      map[code] = id;
    }
  }

  return map;
}

/**
 * The invoice total with tax, as an integer scaled by 1,000,000 (six decimals),
 * so `12.50` is `12500000n`.
 */
export function invoiceTotal(lines: readonly AccountingInvoiceLine[]): bigint {
  let total = 0n;

  for (const line of lines) {
    const net = (scaled(line.quantity) * scaled(line.unitPrice)) / 1_000_000n;

    total += net + (net * scaled(line.taxRate)) / 100_000_000n;
  }

  return total;
}

/**
 * The `SyncProviderError` for a failed HTTP response, in the shared vocabulary:
 * 401 and 403 `unauthorized`, 409 `conflict`, 408, 425 and 5xx `transient`, 429
 * `rate_limited` and any other 4xx `permanent`. `retryAfterSeconds` comes from
 * the provider's rate-limit headers.
 */
export function syncErrorOfStatus(
  status: number,
  message: string,
  options: {
    readonly code?: string;
    readonly retryAfterSeconds?: number;
    readonly scope?: "record" | "connection";
  } = {},
): SyncProviderError {
  let kind: SyncErrorKind = "permanent";

  if (status === 401 || status === 403) {
    kind = "unauthorized";
  } else if (status === 409) {
    kind = "conflict";
  } else if (status === 429) {
    kind = "rate_limited";
  } else if (status === 408 || status === 425 || status >= 500) {
    kind = "transient";
  }

  return new SyncProviderError(message, {
    kind,
    code: options.code ?? String(status),
    ...(options.retryAfterSeconds === undefined
      ? {}
      : { retryAfterSeconds: options.retryAfterSeconds }),
    ...(options.scope === undefined ? {} : { scope: options.scope }),
  });
}

/**
 * Reads a `Retry-After` header: seconds, or an HTTP date relative to `now`.
 * Returns undefined when it is missing or unreadable.
 */
export function retryAfterSecondsOf(
  value: string | null | undefined,
  now: number = Date.now(),
): number | undefined {
  if (value === null || value === undefined || value.trim() === "") {
    return undefined;
  }

  const seconds = Number(value);

  if (Number.isFinite(seconds)) {
    return Math.max(0, seconds);
  }

  const at = Date.parse(value);

  return Number.isNaN(at)
    ? undefined
    : Math.max(0, Math.ceil((at - now) / 1000));
}

function rejected(result: Result<unknown>): SyncProviderError {
  return new SyncProviderError(
    result.error?.message ?? "The payload is invalid",
    { kind: "permanent", code: "SYNC_ACCOUNTING_PAYLOAD_INVALID" },
  );
}

/** What `push` of an accounting adapter does with one validated payload. */
export interface AccountingPushHandlers {
  contact(input: {
    readonly request: SyncPushRequest;
    readonly payload: AccountingContact;
  }): Promise<SyncPushResult>;
  invoice(input: {
    readonly request: SyncPushRequest;
    readonly payload: AccountingInvoice;
  }): Promise<SyncPushResult>;
  posting(input: {
    readonly request: SyncPushRequest;
    readonly payload: AccountingPosting;
  }): Promise<SyncPushResult>;
}

/**
 * A `push` for `SyncProvider` that validates the payload of each entity and
 * hands it to the matching handler. An unknown entity or an invalid payload
 * throws a `permanent` `SyncProviderError`, so the record fails instead of
 * retrying.
 */
export function accountingPush(
  handlers: AccountingPushHandlers,
): SyncProvider["push"] {
  return (request) => {
    switch (request.entity) {
      case "contact": {
        const parsed = parseAccountingContact(request.payload);

        return parsed.ok
          ? handlers.contact({ request, payload: parsed.data })
          : Promise.reject(rejected(parsed));
      }

      case "invoice": {
        const parsed = parseAccountingInvoice(request.payload);

        return parsed.ok
          ? handlers.invoice({ request, payload: parsed.data })
          : Promise.reject(rejected(parsed));
      }

      case "posting": {
        const parsed = parseAccountingPosting(request.payload);

        return parsed.ok
          ? handlers.posting({ request, payload: parsed.data })
          : Promise.reject(rejected(parsed));
      }

      default: {
        return Promise.reject(
          new SyncProviderError(
            `The entity "${request.entity}" is not an accounting entity`,
            { kind: "permanent", code: "SYNC_ACCOUNTING_ENTITY_UNKNOWN" },
          ),
        );
      }
    }
  };
}

export interface MemoryAccountingProvider extends SyncProvider {
  /** What was pushed, in order, with the remote id each got. */
  readonly pushed: readonly {
    readonly entity: AccountingEntity;
    readonly remoteId: string;
    readonly payload: unknown;
  }[];
  /** Records a payment on an invoice that was pushed. */
  recordPayment(input: {
    readonly invoiceRemoteId: string;
    readonly paid: string;
    readonly paidOn?: string;
  }): void;
}

/**
 * An in-memory accounting provider for tests and for trying `run` without an
 * accounting package. It validates payloads like a real adapter, returns the
 * same remote id for the same idempotency key and reports payments on the
 * `payments` stream.
 */
export function memoryAccountingProvider(
  options: { readonly name?: string } = {},
): MemoryAccountingProvider {
  const pushed: {
    entity: AccountingEntity;
    remoteId: string;
    payload: unknown;
  }[] = [];

  const byKey = new Map<string, string>();
  const invoices = new Map<string, AccountingInvoice>();
  const payments = new Map<string, AccountingPaymentStatus>();
  let counter = 0;

  const store = (
    entity: AccountingEntity,
    request: SyncPushRequest,
    payload: unknown,
  ): Promise<SyncPushResult> => {
    const remoteId =
      request.remoteId ??
      byKey.get(request.idempotencyKey) ??
      `mem-${(counter += 1)}`;

    byKey.set(request.idempotencyKey, remoteId);
    pushed.push({ entity, remoteId, payload });

    return Promise.resolve({ remoteId });
  };

  return {
    apiVersion: 1,
    name: options.name ?? "memory-accounting",
    entities: ACCOUNTING_ENTITIES,
    pushed,
    push: accountingPush({
      contact: ({ request, payload }) => store("contact", request, payload),
      invoice: async ({ request, payload }) => {
        const result = await store("invoice", request, payload);

        invoices.set(result.remoteId, payload);

        return result;
      },
      posting: ({ request, payload }) => store("posting", request, payload),
    }),
    pull: (request: SyncPullRequest): Promise<SyncPullPage> => {
      if (request.stream !== ACCOUNTING_PAYMENT_STREAM) {
        return Promise.reject(
          new SyncProviderError(`Unknown stream "${request.stream}"`, {
            kind: "permanent",
          }),
        );
      }

      const items: SyncPullItem[] = [...payments.entries()].map(
        ([remoteId, data]) => ({
          entity: ACCOUNTING_PAYMENT_ENTITY,
          remoteId,
          data,
        }),
      );

      return Promise.resolve({ items, cursor: items.length, done: true });
    },
    recordPayment({ invoiceRemoteId, paid, paidOn }) {
      const invoice = invoices.get(invoiceRemoteId);

      if (invoice === undefined) {
        throw new SyncProviderError(`No invoice ${invoiceRemoteId}`, {
          kind: "permanent",
          code: "404",
        });
      }

      const total = invoiceTotal(invoice.lines);
      const settled = scaled(paid) >= total;

      payments.set(invoiceRemoteId, {
        invoiceRemoteId,
        state: settled ? "paid" : "partially_paid",
        paid,
        currency: invoice.currency,
        ...(paidOn === undefined ? {} : { paidOn }),
      });
    },
  };
}

/** The connection setting `division` or any other number, as text. */
export function settingText(
  connection: SyncConnectionInfo,
  key: string,
): string | undefined {
  const value = connection.settings[key];

  return typeof value === "number" ? String(value) : text(value);
}
