import type {
  AccountingContact,
  AccountingInvoice,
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

import type { ExactClient, ExactClientOptions, Json } from "./client.ts";

import { exactClient, guid, obj, odataString, str } from "./client.ts";

export interface ExactSyncOptions extends Omit<
  ExactClientOptions,
  "accessToken"
> {
  /** The OAuth2 access token provider for a connection. */
  readonly accessToken: (
    connection: SyncConnectionInfo,
  ) => ExactClientOptions["accessToken"];
  /** Defaults to `exact-online`. */
  readonly name?: string;
}

/** The connection settings the adapter reads. */
export interface ExactSettings {
  /** The division (administration) number. Looked up with `Me` when absent. */
  readonly division?: number | string;
  /** The sales journal code, such as `70`. Required for invoices. */
  readonly salesJournal: string;
  /** The general journal code, such as `90`. Required for postings. */
  readonly generalJournal?: string;
  /** Tax rate in percent (`"21"`) to the Exact VAT code (`"2"`). */
  readonly vatCodes?: Readonly<Record<string, string>>;
  /** Your ledger account code to the Exact GL account id (a GUID). */
  readonly ledgerAccounts?: Readonly<Record<string, string>>;
  /** The payment condition code for invoices. */
  readonly paymentCondition?: string;
}

const permanent = (message: string, code: string): SyncProviderError =>
  new SyncProviderError(message, { kind: "permanent", code });

const setting = (
  connection: SyncConnectionInfo,
  key: string,
): string | undefined => str(connection.settings[key]);

/** The OData date literal Exact reads: `YYYY-MM-DDT00:00:00`. */
const dateOf = (day: string): string => `${day}T00:00:00`;

export function accountBody(contact: AccountingContact): Json {
  return {
    Name: contact.name,
    Status: "C",
    ...(contact.reference === undefined ? {} : { Code: contact.reference }),
    ...(contact.email === undefined ? {} : { Email: contact.email }),
    ...(contact.phone === undefined ? {} : { Phone: contact.phone }),
    ...(contact.vatNumber === undefined
      ? {}
      : { VATNumber: contact.vatNumber }),
    ...(contact.cocNumber === undefined
      ? {}
      : { ChamberOfCommerce: contact.cocNumber }),
    ...(contact.address?.street === undefined
      ? {}
      : { AddressLine1: contact.address.street }),
    ...(contact.address?.postalCode === undefined
      ? {}
      : { Postcode: contact.address.postalCode }),
    ...(contact.address?.city === undefined
      ? {}
      : { City: contact.address.city }),
    ...(contact.address?.country === undefined
      ? {}
      : { Country: contact.address.country }),
  };
}

export function salesInvoiceBody(
  invoice: AccountingInvoice,
  connection: SyncConnectionInfo,
): Json {
  const journal = setting(connection, "salesJournal");

  if (journal === undefined) {
    throw permanent(
      "The connection needs settings.salesJournal",
      "EXACT_JOURNAL_MISSING",
    );
  }

  const vatCodes = obj(connection.settings["vatCodes"]);
  const ledger = getLedgerAccounts(connection.settings);
  const condition = setting(connection, "paymentCondition");

  const lines = invoice.lines.map((line) => {
    const vat = str(vatCodes[line.taxRate]);

    if (vat === undefined) {
      throw permanent(
        `settings.vatCodes has no Exact VAT code for ${line.taxRate} percent`,
        "EXACT_VAT_UNMAPPED",
      );
    }

    if (line.ledgerAccount === undefined) {
      throw permanent(
        "An Exact invoice line needs a ledgerAccount",
        "EXACT_LEDGER_MISSING",
      );
    }

    const account = ledger[line.ledgerAccount];

    if (account === undefined) {
      throw permanent(
        `settings.ledgerAccounts has no Exact GL account for ${line.ledgerAccount}`,
        "EXACT_LEDGER_UNMAPPED",
      );
    }

    return {
      Description: line.description,
      Quantity: Number(line.quantity),
      UnitPrice: Number(line.unitPrice),
      GLAccount: guid(account),
      VATCode: vat,
    };
  });

  return {
    OrderedBy: guid(invoice.contactRemoteId),
    Journal: journal,
    Currency: invoice.currency,
    InvoiceDate: dateOf(invoice.issueDate),
    YourRef: invoice.reference ?? invoice.number,
    Description: invoice.number,
    ...(condition === undefined ? {} : { PaymentCondition: condition }),
    SalesInvoiceLines: lines,
  };
}

export function journalEntryBody(
  posting: AccountingPosting,
  connection: SyncConnectionInfo,
): Json {
  const journal = setting(connection, "generalJournal");

  if (journal === undefined) {
    throw permanent(
      "The connection needs settings.generalJournal",
      "EXACT_JOURNAL_MISSING",
    );
  }

  const ledger = getLedgerAccounts(connection.settings);

  return {
    JournalCode: journal,
    EntryDate: dateOf(posting.date),
    Reference: posting.reference ?? posting.description,
    Description: posting.description,
    GeneralJournalEntryLines: posting.lines.map((line) => {
      const account = ledger[line.account];

      if (account === undefined) {
        throw permanent(
          `settings.ledgerAccounts has no Exact GL account for ${line.account}`,
          "EXACT_LEDGER_UNMAPPED",
        );
      }

      // Exact signs the amount: debit is positive, credit is negative.
      const amount =
        line.debit === undefined
          ? -Number(line.credit ?? "0")
          : Number(line.debit);

      return {
        GLAccount: guid(account),
        AmountFC: amount,
        Description: line.description ?? posting.description,
      };
    }),
  };
}

const idOf = (record: Json, key: string): string => {
  const id = str(record[key]);

  if (id === undefined) {
    throw permanent(`Exact Online answered without ${key}`, "EXACT_NO_ID");
  }

  return id;
};

/** A sync provider for Exact Online over the accounting payloads. */
export function exactOnlineSync(options: ExactSyncOptions): SyncProvider {
  const clientOf = (connection: SyncConnectionInfo): ExactClient =>
    exactClient({
      accessToken: options.accessToken(connection),
      ...(options.baseUrl === undefined ? {} : { baseUrl: options.baseUrl }),
      ...(options.fetch === undefined ? {} : { fetch: options.fetch }),
      ...(options.now === undefined ? {} : { now: options.now }),
    });

  const divisionOf = async (
    connection: SyncConnectionInfo,
    client: ExactClient,
  ): Promise<string> => {
    const configured = setting(connection, "division");

    if (configured !== undefined) {
      if (!/^\d+$/u.test(configured)) {
        throw permanent(
          "settings.division must be the division number",
          "EXACT_DIVISION_INVALID",
        );
      }

      return configured;
    }

    const me = await client.request(
      "GET",
      "/api/v1/current/Me?$select=CurrentDivision",
    );

    const [first] = me.results;

    return idOf(first ?? me.record, "CurrentDivision");
  };

  const api = async (
    connection: SyncConnectionInfo,
    client: ExactClient,
    path: string,
  ): Promise<string> =>
    `/api/v1/${await divisionOf(connection, client)}/${path}`;

  return {
    apiVersion: 1,
    name: options.name ?? "exact-online",
    entities: ACCOUNTING_ENTITIES,
    // Exact allows 60 calls a minute and 5,000 a day per division and app.
    limits: { batch: 10, concurrency: 1 },
    push: accountingPush({
      async contact({ request, payload: contact }): Promise<SyncPushResult> {
        const client = clientOf(request.connection);
        const body = accountBody(contact);

        if (request.remoteId !== undefined) {
          await client.request(
            "PUT",
            await api(
              request.connection,
              client,
              `crm/Accounts(guid'${guid(request.remoteId)}')`,
            ),
            body,
          );

          return { remoteId: request.remoteId };
        }

        const created = await client.request(
          "POST",
          await api(request.connection, client, "crm/Accounts"),
          body,
        );

        return { remoteId: idOf(created.record, "ID") };
      },

      async invoice({ request, payload: invoice }): Promise<SyncPushResult> {
        // Exact does not change a posted invoice, so an invoice that synced
        // before is left as it is.
        if (request.remoteId !== undefined) {
          return { remoteId: request.remoteId };
        }

        const client = clientOf(request.connection);
        const body = salesInvoiceBody(invoice, request.connection);
        const reference = invoice.reference ?? invoice.number;

        // Exact takes no idempotency key, so a retried create looks for the
        // invoice by its reference first.
        const existing = await client.request(
          "GET",
          `${await api(request.connection, client, "salesinvoice/SalesInvoices")}?$select=InvoiceID&$filter=${encodeURIComponent(`YourRef eq ${odataString(reference)}`)}`,
        );

        const [found] = existing.results;

        if (found !== undefined) {
          return { remoteId: idOf(found, "InvoiceID") };
        }

        const created = await client.request(
          "POST",
          await api(request.connection, client, "salesinvoice/SalesInvoices"),
          body,
        );

        return { remoteId: idOf(created.record, "InvoiceID") };
      },

      async posting({ request, payload: posting }): Promise<SyncPushResult> {
        if (request.remoteId !== undefined) {
          return { remoteId: request.remoteId };
        }

        const client = clientOf(request.connection);

        const created = await client.request(
          "POST",
          await api(
            request.connection,
            client,
            "generaljournalentry/GeneralJournalEntries",
          ),
          journalEntryBody(posting, request.connection),
        );

        return { remoteId: idOf(created.record, "EntryID") };
      },
    }),

    async pull(request) {
      if (request.stream !== ACCOUNTING_PAYMENT_STREAM) {
        throw permanent(
          `Exact Online has no stream "${request.stream}"`,
          "EXACT_STREAM_UNKNOWN",
        );
      }

      const client = clientOf(request.connection);
      const cursor = str(obj(request.cursor)["next"]);

      const answer = await client.request(
        "GET",
        cursor ??
          `${await api(request.connection, client, "read/financial/ReceivablesList")}?$select=InvoiceId,Amount,CurrencyCode,InvoiceNumber`,
      );

      const items: SyncPullItem[] = [];

      for (const row of answer.results) {
        const id = str(row["InvoiceId"]);
        const amount = str(row["Amount"]);

        if (id !== undefined && amount !== undefined) {
          const data: AccountingPaymentStatus = {
            invoiceRemoteId: id,
            state: "open",
            paid: "0",
            outstanding: amount,
            currency: str(row["CurrencyCode"]) ?? "EUR",
          };

          items.push({ entity: ACCOUNTING_PAYMENT_ENTITY, remoteId: id, data });
        }
      }

      return {
        items,
        cursor: answer.next === undefined ? {} : { next: answer.next },
        done: answer.next === undefined,
      };
    },
  };
}
