import type {
  AccountingContact,
  AccountingInvoice,
  AccountingPosting,
  AccountingPaymentState,
  AccountingPaymentStatus,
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

import type {
  Body,
  Json,
  MoneybirdClient,
  MoneybirdClientOptions,
} from "./client.ts";

import { moneybirdClient, obj, pathId, str } from "./client.ts";

export interface MoneybirdSyncOptions extends Omit<
  MoneybirdClientOptions,
  "administrationId" | "token"
> {
  /**
   * The token for a connection. Defaults to `connection.settings.token`-free:
   * pass your credential provider here.
   */
  readonly token: (connection: SyncConnectionInfo) => string | Promise<string>;
  /** Defaults to `moneybird`. */
  readonly name?: string;
  /**
   * `Manual` sends a created invoice right away without mailing it, which gives
   * it its invoice number. Leave it out to create drafts.
   */
  readonly send?: "Manual" | "Email";
  /** Invoices per page on the `payments` stream. Default 100, at most 100. */
  readonly pageSize?: number;
}

/** The connection settings the adapter reads. */
export interface MoneybirdSettings {
  /** The Moneybird administration id. */
  readonly administrationId: string;
  /** Tax rate in percent, such as `"21"`, to the Moneybird tax rate id. */
  readonly taxRates?: Readonly<Record<string, string>>;
  /** Your ledger account code to the Moneybird ledger account id. */
  readonly ledgerAccounts?: Readonly<Record<string, string>>;
  /** The payment condition for created invoices. */
  readonly paymentConditionId?: string;
  /** The workflow for created invoices. */
  readonly workflowId?: string;
  /** The document style for created invoices. */
  readonly documentStyleId?: string;
}

const permanent = (message: string, code: string): SyncProviderError =>
  new SyncProviderError(message, { kind: "permanent", code });

const textSetting = (
  connection: SyncConnectionInfo,
  key: string,
): string | undefined => str(connection.settings[key]);

function administrationOf(connection: SyncConnectionInfo): string {
  const id = textSetting(connection, "administrationId");

  if (id === undefined) {
    throw permanent(
      "The connection needs settings.administrationId",
      "MONEYBIRD_ADMINISTRATION_MISSING",
    );
  }

  return id;
}

export function contactBody(contact: AccountingContact): Json {
  return {
    contact: {
      company_name: contact.name,
      ...(contact.reference === undefined
        ? {}
        : { customer_id: contact.reference }),
      ...(contact.email === undefined
        ? {}
        : { send_invoices_to_email: contact.email }),
      ...(contact.phone === undefined ? {} : { phone: contact.phone }),
      ...(contact.vatNumber === undefined
        ? {}
        : { tax_number: contact.vatNumber }),
      ...(contact.cocNumber === undefined
        ? {}
        : { chamber_of_commerce: contact.cocNumber }),
      ...(contact.iban === undefined ? {} : { sepa_iban: contact.iban }),
      ...(contact.address?.street === undefined
        ? {}
        : { address1: contact.address.street }),
      ...(contact.address?.postalCode === undefined
        ? {}
        : { zipcode: contact.address.postalCode }),
      ...(contact.address?.city === undefined
        ? {}
        : { city: contact.address.city }),
      ...(contact.address?.country === undefined
        ? {}
        : { country: contact.address.country }),
    },
  };
}

export function invoiceBody(
  invoice: AccountingInvoice,
  connection: SyncConnectionInfo,
): Json {
  const taxRates = obj(connection.settings["taxRates"]);
  const ledger = getLedgerAccounts(connection.settings);
  const paymentConditionId = textSetting(connection, "paymentConditionId");
  const workflowId = textSetting(connection, "workflowId");
  const documentStyleId = textSetting(connection, "documentStyleId");

  const details = invoice.lines.map((line) => {
    const taxRateId = str(taxRates[line.taxRate]);

    if (taxRateId === undefined) {
      throw permanent(
        `settings.taxRates has no Moneybird tax rate for ${line.taxRate} percent`,
        "MONEYBIRD_TAX_RATE_UNMAPPED",
      );
    }

    const ledgerId =
      line.ledgerAccount === undefined ? undefined : ledger[line.ledgerAccount];

    if (line.ledgerAccount !== undefined && ledgerId === undefined) {
      throw permanent(
        `settings.ledgerAccounts has no Moneybird ledger account for ${line.ledgerAccount}`,
        "MONEYBIRD_LEDGER_UNMAPPED",
      );
    }

    return {
      description: line.description,
      price: line.unitPrice,
      amount: line.quantity,
      tax_rate_id: taxRateId,
      ...(ledgerId === undefined ? {} : { ledger_account_id: ledgerId }),
    };
  });

  return {
    sales_invoice: {
      contact_id: invoice.contactRemoteId,
      reference: invoice.reference ?? invoice.number,
      invoice_date: invoice.issueDate,
      currency: invoice.currency,
      prices_are_incl_tax: false,
      ...(paymentConditionId === undefined
        ? {}
        : { payment_conditions_id: paymentConditionId }),
      ...(workflowId === undefined ? {} : { workflow_id: workflowId }),
      ...(documentStyleId === undefined
        ? {}
        : { document_style_id: documentStyleId }),
      details_attributes: details,
    },
  };
}

export function journalBody(
  posting: AccountingPosting,
  connection: SyncConnectionInfo,
): Json {
  const ledger = getLedgerAccounts(connection.settings);

  return {
    general_journal_document: {
      reference: posting.reference ?? posting.description,
      date: posting.date,
      journal_entries_attributes: posting.lines.map((line) => {
        const ledgerId = ledger[line.account];

        if (ledgerId === undefined) {
          throw permanent(
            `settings.ledgerAccounts has no Moneybird ledger account for ${line.account}`,
            "MONEYBIRD_LEDGER_UNMAPPED",
          );
        }

        return {
          ledger_account_id: ledgerId,
          ...(line.debit === undefined ? {} : { debit: line.debit }),
          ...(line.credit === undefined ? {} : { credit: line.credit }),
          ...(line.description === undefined
            ? {}
            : { description: line.description }),
        };
      }),
    },
  };
}

/** The payment state of a Moneybird sales invoice. */
export function paymentStateOf(invoice: Json): AccountingPaymentState {
  const state = str(invoice["state"]);
  const paid = Number(str(invoice["total_paid"]) ?? "0");

  if (state === "paid") {
    return "paid";
  }

  if (state === "uncollectible") {
    return "void";
  }

  return paid > 0 ? "partially_paid" : "open";
}

function paymentStatusOf(invoice: Json): AccountingPaymentStatus | undefined {
  const id = str(invoice["id"]);
  const paidOn = str(invoice["paid_at"]);

  if (id === undefined) {
    return undefined;
  }

  return {
    invoiceRemoteId: id,
    state: paymentStateOf(invoice),
    paid: str(invoice["total_paid"]) ?? "0.00",
    currency: str(invoice["currency"]) ?? "EUR",
    ...(paidOn === undefined ? {} : { paidOn }),
  };
}

const idOf = (response: Body): string => {
  const id = str(obj(response)["id"]);

  if (id === undefined) {
    throw new SyncProviderError("Moneybird answered without an id", {
      kind: "permanent",
      code: "MONEYBIRD_NO_ID",
    });
  }

  return id;
};

const versionOf = (response: Body): { readonly remoteVersion?: string } => {
  const version = str(obj(response)["version"]);

  return version === undefined ? {} : { remoteVersion: version };
};

const done = (response: Body): SyncPushResult => ({
  remoteId: idOf(response),
  ...versionOf(response),
});

/** A sync provider for Moneybird (API v2) over the accounting payloads. */
export function moneybirdSync(options: MoneybirdSyncOptions): SyncProvider {
  const pageSize = Math.min(Math.max(options.pageSize ?? 100, 1), 100);

  const clientOf = async (
    connection: SyncConnectionInfo,
  ): Promise<MoneybirdClient> =>
    moneybirdClient({
      token: await options.token(connection),
      administrationId: administrationOf(connection),
      ...(options.fetch === undefined ? {} : { fetch: options.fetch }),
      ...(options.baseUrl === undefined ? {} : { baseUrl: options.baseUrl }),
    });

  /** The remote record with this lookup path, or null when Moneybird has none. */
  const find = async (
    client: MoneybirdClient,
    path: string,
  ): Promise<string | null> => {
    try {
      return idOf(await client.request("GET", path));
    } catch (error) {
      if (error instanceof SyncProviderError && error.code === "404") {
        return null;
      }

      throw error;
    }
  };

  return {
    apiVersion: 1,
    name: options.name ?? "moneybird",
    entities: ACCOUNTING_ENTITIES,
    // Moneybird allows 150 requests per 5 minutes per token.
    limits: { batch: 20, concurrency: 1 },
    push: accountingPush({
      async contact({ request, payload: contact }) {
        const client = await clientOf(request.connection);

        const remoteId =
          request.remoteId ??
          (contact.reference === undefined
            ? null
            : await find(
                client,
                `/contacts/customer_id/${encodeURIComponent(contact.reference)}.json`,
              ));

        return done(
          await (remoteId === null
            ? client.request("POST", "/contacts.json", {
                body: contactBody(contact),
              })
            : client.request("PATCH", `/contacts/${pathId(remoteId)}.json`, {
                body: contactBody(contact),
              })),
        );
      },

      async invoice({ request, payload: invoice }) {
        const client = await clientOf(request.connection);
        const body = invoiceBody(invoice, request.connection);
        const reference = invoice.reference ?? invoice.number;

        // Moneybird takes no idempotency key, so a retried create looks the
        // invoice up by its reference first.
        const remoteId =
          request.remoteId ??
          (await find(
            client,
            `/sales_invoices/find_by_reference/${encodeURIComponent(reference)}.json`,
          ));

        if (remoteId !== null) {
          return done(
            await client.request(
              "PATCH",
              `/sales_invoices/${pathId(remoteId)}.json`,
              { body },
            ),
          );
        }

        const created = await client.request("POST", "/sales_invoices.json", {
          body,
        });

        if (options.send !== undefined) {
          await client.request(
            "PATCH",
            `/sales_invoices/${pathId(idOf(created))}/send_invoice.json`,
            {
              body: {
                sales_invoice_sending: { delivery_method: options.send },
              },
            },
          );
        }

        return done(created);
      },

      async posting({ request, payload: posting }) {
        const client = await clientOf(request.connection);
        const body = journalBody(posting, request.connection);

        return done(
          await (request.remoteId === undefined
            ? client.request(
                "POST",
                "/documents/general_journal_documents.json",
                { body },
              )
            : client.request(
                "PATCH",
                `/documents/general_journal_documents/${pathId(request.remoteId)}.json`,
                { body },
              )),
        );
      },
    }),

    async pull(request) {
      if (request.stream !== ACCOUNTING_PAYMENT_STREAM) {
        throw permanent(
          `Moneybird has no stream "${request.stream}"`,
          "MONEYBIRD_STREAM_UNKNOWN",
        );
      }

      const client = await clientOf(request.connection);
      const cursor = obj(request.cursor);
      const page = Number(cursor["page"] ?? 1);

      const response = await client.request("GET", "/sales_invoices.json", {
        query: {
          page: String(page),
          per_page: String(pageSize),
          filter: "state:open|pending_payment|reminded|late|paid|uncollectible",
        },
      });

      const rows: readonly unknown[] = Array.isArray(response) ? response : [];
      const items: SyncPullItem[] = [];

      for (const row of rows) {
        const status = paymentStatusOf(obj(row));

        if (status !== undefined) {
          items.push({
            entity: ACCOUNTING_PAYMENT_ENTITY,
            remoteId: status.invoiceRemoteId,
            data: status,
          });
        }
      }

      const finished = rows.length < pageSize;

      return {
        items,
        cursor: finished ? { page: 1 } : { page: page + 1 },
        done: finished,
      };
    },
  };
}

export interface MoneybirdLedgerAccount {
  readonly id: string;
  readonly name: string;
  /** Moneybird's account type, such as `revenue`. */
  readonly type: string;
  /** Your bookkeeping code, when the account has one. */
  readonly code?: string;
}

/**
 * Lists the administration's ledger accounts so you can build the
 * `ledgerAccounts` map: pick the Moneybird id for each of your account codes.
 */
export async function listMoneybirdLedgerAccounts(
  options: MoneybirdClientOptions,
): Promise<readonly MoneybirdLedgerAccount[]> {
  const response = await moneybirdClient(options).request(
    "GET",
    "/ledger_accounts.json",
  );

  const rows: readonly unknown[] = Array.isArray(response) ? response : [];

  return rows.flatMap((row): MoneybirdLedgerAccount[] => {
    const fields = obj(row);
    const id = str(fields["id"]);
    const code = str(fields["account_id"]);

    return id === undefined
      ? []
      : [
          {
            id,
            name: str(fields["name"]) ?? id,
            type: str(fields["account_type"]) ?? "unknown",
            ...(code === undefined ? {} : { code }),
          },
        ];
  });
}
