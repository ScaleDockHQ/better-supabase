import type {
  AccountingContact,
  AccountingInvoice,
  AccountingPaymentState,
  AccountingPaymentStatus,
  AccountingPosting,
  SyncConnectionInfo,
  SyncProvider,
  SyncPullItem,
  SyncPushResult,
} from "better-supabase/blocks/sync";

import {
  ACCOUNTING_ENTITIES,
  ACCOUNTING_PAYMENT_ENTITY,
  ACCOUNTING_PAYMENT_STREAM,
  accountingPush,
  getLedgerAccounts,
  SyncProviderError,
} from "better-supabase/blocks/sync";

import type { Json, VismaClient, VismaClientOptions } from "./client.ts";

import { guid, obj, odataString, str, vismaClient } from "./client.ts";

export interface VismaSyncOptions extends Omit<
  VismaClientOptions,
  "accessToken"
> {
  /** The OAuth2 access token provider for a connection. */
  readonly accessToken: (
    connection: SyncConnectionInfo,
  ) => VismaClientOptions["accessToken"];
  /** Defaults to `visma-eaccounting`. */
  readonly name?: string;
  /**
   * `draft` (the default) creates a customer invoice draft that a person
   * reviews and books in eAccounting. `invoice` converts the draft right away,
   * which books it and gives it its invoice number.
   */
  readonly invoices?: "draft" | "invoice";
  /** Invoices per page on the `payments` stream. Default 100, at most 1000. */
  readonly pageSize?: number;
}

/** The connection settings the adapter reads. */
export interface VismaSettings {
  /** The terms of payment id (a GUID) for new customers. Required by Visma. */
  readonly termsOfPaymentId: string;
  /** Tax rate in percent (`"21"`) to the Visma VAT rate id (a GUID). */
  readonly vatRates?: Readonly<Record<string, string>>;
  /** Your ledger account code to the Visma account number, such as `8000`. */
  readonly ledgerAccounts?: Readonly<Record<string, string>>;
  /** Create customers as private persons. Default false (businesses). */
  readonly privatePerson?: boolean;
  /** The voucher type number for postings. Default 2, a manual voucher. */
  readonly voucherType?: number;
}

const permanent = (message: string, code: string): SyncProviderError =>
  new SyncProviderError(message, { kind: "permanent", code });

const setting = (
  connection: SyncConnectionInfo,
  key: string,
): string | undefined => str(connection.settings[key]);

/** A Visma account number: digits only, sent as a number. */
function accountNumber(value: string, code: string): number {
  if (!/^\d{1,9}$/u.test(value)) {
    throw permanent(
      `settings.ledgerAccounts maps ${code} to "${value}", which is not a Visma account number`,
      "VISMA_ACCOUNT_INVALID",
    );
  }

  return Number(value);
}

export function customerBody(
  contact: AccountingContact,
  connection: SyncConnectionInfo,
): Json {
  const terms = setting(connection, "termsOfPaymentId");

  if (terms === undefined) {
    throw permanent(
      "The connection needs settings.termsOfPaymentId",
      "VISMA_TERMS_MISSING",
    );
  }

  return {
    Name: contact.name,
    IsPrivatePerson: connection.settings["privatePerson"] === true,
    IsActive: true,
    TermsOfPaymentId: guid(terms),
    ...(contact.reference === undefined
      ? {}
      : { CustomerNumber: contact.reference }),
    ...(contact.email === undefined ? {} : { EmailAddress: contact.email }),
    ...(contact.phone === undefined ? {} : { Telephone: contact.phone }),
    ...(contact.vatNumber === undefined
      ? {}
      : { VatNumber: contact.vatNumber }),
    ...(contact.cocNumber === undefined
      ? {}
      : { CorporateIdentityNumber: contact.cocNumber }),
    ...(contact.address?.street === undefined
      ? {}
      : { InvoiceAddress1: contact.address.street }),
    ...(contact.address?.postalCode === undefined
      ? {}
      : { InvoicePostalCode: contact.address.postalCode }),
    ...(contact.address?.city === undefined
      ? {}
      : { InvoiceCity: contact.address.city }),
    ...(contact.address?.country === undefined
      ? {}
      : { InvoiceCountryCode: contact.address.country }),
  };
}

export function invoiceDraftBody(
  invoice: AccountingInvoice,
  connection: SyncConnectionInfo,
): Json {
  const vatRates = obj(connection.settings["vatRates"]);
  const ledger = getLedgerAccounts(connection.settings);

  const rows = invoice.lines.map((line, index) => {
    const vat = str(vatRates[line.taxRate]);

    if (vat === undefined) {
      throw permanent(
        `settings.vatRates has no Visma VAT rate for ${line.taxRate} percent`,
        "VISMA_VAT_UNMAPPED",
      );
    }

    const mapped =
      line.ledgerAccount === undefined ? undefined : ledger[line.ledgerAccount];

    if (line.ledgerAccount !== undefined && mapped === undefined) {
      throw permanent(
        `settings.ledgerAccounts has no Visma account for ${line.ledgerAccount}`,
        "VISMA_LEDGER_UNMAPPED",
      );
    }

    return {
      LineNumber: index + 1,
      IsTextRow: false,
      Text: line.description,
      Quantity: Number(line.quantity),
      UnitPrice: Number(line.unitPrice),
      VatRateId: guid(vat),
      ...(mapped === undefined || line.ledgerAccount === undefined
        ? {}
        : { AccountNumber: accountNumber(mapped, line.ledgerAccount) }),
    };
  });

  return {
    CustomerId: guid(invoice.contactRemoteId),
    InvoiceDate: invoice.issueDate,
    DueDate: invoice.dueDate,
    CurrencyCode: invoice.currency,
    YourReference: invoice.reference ?? invoice.number,
    OurReference: invoice.number,
    // 0 is "normal": no Swedish ROT or RUT reduction.
    RotReducedInvoicingType: 0,
    EuThirdParty: false,
    Rows: rows,
  };
}

export function voucherBody(
  posting: AccountingPosting,
  connection: SyncConnectionInfo,
): Json {
  const ledger = getLedgerAccounts(connection.settings);
  const type = Number(connection.settings["voucherType"] ?? 2);

  return {
    VoucherDate: posting.date,
    VoucherText:
      posting.reference === undefined
        ? posting.description
        : `${posting.reference} ${posting.description}`,
    VoucherType: Number.isInteger(type) ? type : 2,
    Rows: posting.lines.map((line) => {
      const mapped = ledger[line.account];

      if (mapped === undefined) {
        throw permanent(
          `settings.ledgerAccounts has no Visma account for ${line.account}`,
          "VISMA_LEDGER_UNMAPPED",
        );
      }

      return {
        AccountNumber: accountNumber(mapped, line.account),
        DebitAmount: Number(line.debit ?? "0"),
        CreditAmount: Number(line.credit ?? "0"),
        TransactionText: line.description ?? posting.description,
      };
    }),
  };
}

/** The invoice total and the amount still open, in the invoice currency. */
function amountsOf(invoice: Json): {
  readonly total: number;
  readonly remaining: number;
} {
  const total = Number(
    invoice["TotalAmountInvoiceCurrency"] ?? invoice["TotalAmount"] ?? 0,
  );

  const remaining = Number(
    invoice["RemainingAmountInvoiceCurrency"] ??
      invoice["RemainingAmount"] ??
      0,
  );

  // A credit invoice has negative amounts; its state reads the same way.
  return { total: Math.abs(total), remaining: Math.abs(remaining) };
}

/**
 * The payment state of a Visma customer invoice, from its total and the amount
 * still open.
 */
export function paymentStateOf(invoice: Json): AccountingPaymentState {
  const { total, remaining } = amountsOf(invoice);

  if (remaining === 0) {
    return "paid";
  }

  return remaining < total ? "partially_paid" : "open";
}

/** Two decimals, the way Visma reports amounts. */
const money = (value: number): string => value.toFixed(2);

function paymentStatusOf(invoice: Json): AccountingPaymentStatus | undefined {
  const id = str(invoice["Id"]);
  const { total, remaining } = amountsOf(invoice);

  if (
    id === undefined ||
    !Number.isFinite(total) ||
    !Number.isFinite(remaining)
  ) {
    return undefined;
  }

  return {
    invoiceRemoteId: id,
    state: paymentStateOf(invoice),
    paid: money(Math.max(0, total - remaining)),
    outstanding: money(remaining),
    currency: str(invoice["CurrencyCode"]) ?? "EUR",
  };
}

const idOf = (record: Json, what: string): string => {
  const id = str(record["Id"]);

  if (id === undefined) {
    throw permanent(
      `Visma eAccounting answered without the ${what} id`,
      "VISMA_NO_ID",
    );
  }

  return id;
};

/** A sync provider for Visma eAccounting (API v2) over the accounting payloads. */
export function vismaEAccountingSync(options: VismaSyncOptions): SyncProvider {
  const pageSize = Math.min(Math.max(options.pageSize ?? 100, 1), 1000);
  const book = options.invoices === "invoice";

  const clientOf = (connection: SyncConnectionInfo): VismaClient =>
    vismaClient({
      accessToken: options.accessToken(connection),
      ...(options.baseUrl === undefined ? {} : { baseUrl: options.baseUrl }),
      ...(options.fetch === undefined ? {} : { fetch: options.fetch }),
      ...(options.now === undefined ? {} : { now: options.now }),
    });

  /** The id of the first record that matches the OData filter, or undefined. */
  const findOne = async (
    client: VismaClient,
    path: string,
    filter: string,
  ): Promise<string | undefined> => {
    const answer = await client.request("GET", path, {
      query: { $filter: filter, $pagesize: "1" },
    });

    const [first] = answer.rows;

    return first === undefined ? undefined : idOf(first, "found record");
  };

  /** Books a draft; the invoice it turns into has its own id. */
  const convert = async (
    client: VismaClient,
    draftId: string,
  ): Promise<SyncPushResult> => {
    const booked = await client.request(
      "POST",
      `/customerinvoicedrafts/${guid(draftId)}/convert`,
    );

    return { remoteId: idOf(booked.record, "customer invoice") };
  };

  return {
    apiVersion: 1,
    name: options.name ?? "visma-eaccounting",
    entities: ACCOUNTING_ENTITIES,
    // Visma allows 600 calls a minute per client and company.
    limits: { batch: 20, concurrency: 1 },
    push: accountingPush({
      async contact({ request, payload: contact }): Promise<SyncPushResult> {
        const client = clientOf(request.connection);
        const body = customerBody(contact, request.connection);

        // A retried create finds the customer by its number first.
        const remoteId =
          request.remoteId ??
          (contact.reference === undefined
            ? undefined
            : await findOne(
                client,
                "/customers",
                `CustomerNumber eq ${odataString(contact.reference)}`,
              ));

        if (remoteId !== undefined) {
          await client.request("PUT", `/customers/${guid(remoteId)}`, { body });

          return { remoteId };
        }

        const created = await client.request("POST", "/customers", { body });

        return { remoteId: idOf(created.record, "customer") };
      },

      async invoice({ request, payload: invoice }): Promise<SyncPushResult> {
        const client = clientOf(request.connection);
        const body = invoiceDraftBody(invoice, request.connection);
        const reference = invoice.reference ?? invoice.number;
        const filter = `YourReference eq ${odataString(reference)}`;

        if (request.remoteId !== undefined) {
          // A booked invoice is not changed. A draft is updated in place.
          if (!book) {
            await client.request(
              "PUT",
              `/customerinvoicedrafts/${guid(request.remoteId)}`,
              { body },
            );
          }

          return { remoteId: request.remoteId };
        }

        // Visma takes no idempotency key, so a retried create looks for the
        // invoice, and then for its draft, by reference first.
        if (book) {
          const booked = await findOne(client, "/customerinvoices", filter);

          if (booked !== undefined) {
            return { remoteId: booked };
          }
        }

        const draft =
          (await findOne(client, "/customerinvoicedrafts", filter)) ??
          idOf(
            (await client.request("POST", "/customerinvoicedrafts", { body }))
              .record,
            "customer invoice draft",
          );

        return book ? convert(client, draft) : { remoteId: draft };
      },

      async posting({ request, payload: posting }): Promise<SyncPushResult> {
        // A voucher is booked when it is created and is not changed later.
        if (request.remoteId !== undefined) {
          return { remoteId: request.remoteId };
        }

        const client = clientOf(request.connection);

        const created = await client.request("POST", "/vouchers", {
          body: voucherBody(posting, request.connection),
        });

        return { remoteId: idOf(created.record, "voucher") };
      },
    }),

    async pull(request) {
      if (request.stream !== ACCOUNTING_PAYMENT_STREAM) {
        throw permanent(
          `Visma eAccounting has no stream "${request.stream}"`,
          "VISMA_STREAM_UNKNOWN",
        );
      }

      const client = clientOf(request.connection);
      const page = Number(obj(request.cursor)["page"] ?? 1);
      const current = Number.isInteger(page) && page > 0 ? page : 1;

      const answer = await client.request("GET", "/customerinvoices", {
        query: { $page: String(current), $pagesize: String(pageSize) },
      });

      const items: SyncPullItem[] = [];

      for (const row of answer.rows) {
        const status = paymentStatusOf(row);

        if (status !== undefined) {
          items.push({
            entity: ACCOUNTING_PAYMENT_ENTITY,
            remoteId: status.invoiceRemoteId,
            data: status,
          });
        }
      }

      return {
        items,
        cursor: answer.morePages ? { page: current + 1 } : { page: 1 },
        done: !answer.morePages,
      };
    },
  };
}
