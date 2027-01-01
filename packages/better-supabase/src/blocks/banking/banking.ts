import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { XmlParserModule } from "../../core/xml.ts";
import type { CredentialRef } from "../../credentials/provider.ts";
import type { FilterQuery } from "../../list/filter-query.ts";
import type {
  BATCH_ITEM_STATUSES,
  BATCH_STATUSES,
  MATCH_TARGETS,
  TRANSACTION_STATUSES,
} from "../../sql/modules/banking-statuses.ts";
import type { BlockOptions } from "../shared.ts";
import type { BankFileDelivery } from "./delivery.ts";
import type { BankFeed, BankFeedAccount } from "./feed.ts";
import type { BankMatchPlan, BankMatchPolicy } from "./matching.ts";
import type { BankFeedProvider, BankLinkStart } from "./provider.ts";
import type { BankReads } from "./reads.ts";
import type {
  BankDate,
  BankStatementFormat,
  BankStatementInput,
} from "./statement.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { amountText } from "../money-codec.ts";
import { applyTemporal, blockCall, recordOf, recordsOf } from "../shared.ts";
import { syncBankDelivery } from "./delivery.ts";
import { bankFeedOf } from "./feed.ts";
import { bankAccountListSurface, paymentBatchListSurface } from "./lists.ts";
import {
  dateText,
  accountOf,
  connectionOf,
  statementOf,
  transactionOf,
  ruleOf,
  suggestionOf,
  reconciliationOf,
  batchOf,
  importOf,
  sepaFile,
  defined,
  statementArg,
} from "./mappers.ts";
import { planBankMatch } from "./matching.ts";
import { bankFeedProviderOf } from "./provider.ts";
import { bankReads } from "./reads.ts";

/** Where a bank transaction stands. */
export type BankTransactionStatus = (typeof TRANSACTION_STATUSES)[number];

/** What a bank transaction is matched to. */
export type BankMatchTarget = (typeof MATCH_TARGETS)[number];

/** A bank account. `F` types the extra columns the `fields` schema describes. */
export interface BankAccount<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  /** Without spaces, upper case. */
  readonly iban?: string;
  readonly bic?: string;
  readonly currency: string;
  /** Who the account belongs to, as the bank prints it. */
  readonly holder?: string;
  /** The organization's first-choice account in this currency. */
  readonly primary: boolean;
  /** Where the account sits in the organization's own order, lowest first. */
  readonly position: number;
  /** The accounting journal (`bank` or `cash`) the account books to. */
  readonly journalId?: string;
  readonly archivedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  readonly fields: ExtraFields<F>;
}

export interface BankAccountInput<F extends object = Record<never, never>> {
  readonly name?: string;
  /** Checked against its ISO 13616 check digits. */
  readonly iban?: string | null;
  readonly bic?: string | null;
  /** Required when creating an account. */
  readonly currency?: string;
  readonly holder?: string | null;
  /**
   * Making an account primary clears the flag on the other accounts in its
   * currency.
   */
  readonly primary?: boolean;
  /** The account's place in the organization's order, 0 or more. Default: 0. */
  readonly position?: number;
  readonly journalId?: string | null;
  readonly archived?: boolean;
  /** Values for the extra columns, checked by the `fields` schema. */
  readonly fields?: Partial<F>;
}

export interface BankStatement {
  readonly id: string;
  readonly organizationId: string;
  readonly accountId: string;
  readonly reference?: string;
  readonly fromOn?: Temporal.PlainDate;
  readonly untilOn?: Temporal.PlainDate;
  readonly openingBalance?: Money;
  readonly closingBalance?: Money;
  readonly format: BankStatementFormat;
  readonly attachmentId?: string;
  readonly importedBy?: string;
  readonly createdAt: Temporal.Instant;
}

/** What one import added: a transaction seen before is skipped. */
export interface BankStatementImport {
  readonly statement: BankStatement;
  readonly imported: number;
  readonly skipped: number;
}

/** What `syncDelivery` imported. */
export interface BankDeliverySync {
  /** Files read and imported. */
  readonly files: number;
  readonly imported: number;
  readonly skipped: number;
}

export interface BankMatch {
  readonly id: string;
  readonly transactionId: string;
  readonly targetType: BankMatchTarget;
  readonly targetId: string;
  /** Signed like the transaction: the part of it this match covers. */
  readonly amount: Money;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface BankTransaction {
  readonly id: string;
  readonly organizationId: string;
  readonly accountId: string;
  readonly statementId?: string;
  readonly bookedOn: Temporal.PlainDate;
  readonly valueOn?: Temporal.PlainDate;
  /** Negative money left the account. */
  readonly amount: Money;
  readonly counterpartyName?: string;
  readonly counterpartyIban?: string;
  readonly remittance?: string;
  readonly structuredReference?: string;
  readonly endToEndId?: string;
  readonly externalId: string;
  readonly status: BankTransactionStatus;
  /** The bank rule that matched or ignored it. */
  readonly ruleId?: string;
  readonly matchedAt?: Temporal.Instant;
  readonly matchedBy?: string;
  readonly matches: readonly BankMatch[];
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface BankTransactionListOptions {
  readonly status?: BankTransactionStatus;
  readonly since?: BankDate;
  readonly until?: BankDate;
  /** Default 100, at most 500. */
  readonly limit?: number;
  /**
   * The id of the last transaction of the previous page: the page continues
   * strictly after it, newest first (keyset paging, there is no offset). An id
   * that is not a transaction of the account fails with
   * `BANK_TRANSACTION_CURSOR_INVALID`.
   */
  readonly after?: string;
}

/** Why a suggestion scored: each reason adds to `score`. */
export type BankMatchReason =
  | "reference"
  | "remittance"
  | "amount"
  | "counterparty";

/** An open invoice that may be what a transaction pays. */
export interface BankMatchSuggestion {
  readonly targetType: BankMatchTarget;
  readonly targetId: string;
  readonly label: string;
  /** What is still open on the invoice. */
  readonly balance: Money;
  readonly score: number;
  readonly reasons: readonly BankMatchReason[];
  /** The invoice's due date, which `planBankMatch` weighs as date evidence. */
  readonly dueOn?: Temporal.PlainDate;
}

export interface BankMatchInput {
  readonly targetType: BankMatchTarget;
  readonly targetId: string;
  /**
   * Signed like the transaction. Default: the whole transaction; the matches
   * add up to the transaction's amount.
   */
  readonly amount?: Money;
}

export interface BankRule {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  /**
   * A filter tree over `{ accountId, bookedOn, valueOn, amount, direction ("in"
   * or "out"), currency, counterpartyName, counterpartyIban, remittance,
   * structuredReference, endToEndId }`.
   */
  readonly conditions: FilterQuery;
  /**
   * The ledger account a match books the other side to; a rule without one
   * ignores what it matches.
   */
  readonly accountId?: string;
  readonly partyId?: string;
  readonly dimensions: Readonly<Record<string, string>>;
  /** Lower runs first. */
  readonly priority: number;
  readonly active: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface BankRuleInput {
  readonly name?: string;
  readonly conditions?: FilterQuery;
  readonly accountId?: string | null;
  readonly partyId?: string | null;
  readonly dimensions?: Readonly<Record<string, string>>;
  readonly priority?: number;
  readonly active?: boolean;
}

export interface BankRuleRun {
  readonly matched: number;
  readonly ignored: number;
}

/** Where a bank account stands on a day. */
export interface BankReconciliation {
  readonly accountId: string;
  readonly asOf: Temporal.PlainDate;
  /** The last statement with a closing balance up to `asOf`. */
  readonly statementId?: string;
  readonly statementBalance?: Money;
  /** The sum of the imported transactions up to `asOf`. */
  readonly transactionTotal: Money;
  readonly unmatchedCount: number;
  readonly unmatchedTotal: Money;
  /** The balance of the account's ledger account, with accounting. */
  readonly ledgerBalance?: Money;
  /** The statement balance less the ledger balance. */
  readonly difference?: Money;
  /** Nothing unmatched and the statement agrees with the books. */
  readonly reconciled: boolean;
}

/** Where a payment batch stands. */
export type PaymentBatchStatus = (typeof BATCH_STATUSES)[number];

/** Where one payment of a batch stands. */
export type PaymentBatchItemStatus = (typeof BATCH_ITEM_STATUSES)[number];

/** One supplier bill a payment batch pays. */
export interface PaymentBatchItem {
  readonly id: string;
  readonly invoiceId: string;
  readonly partyId: string;
  readonly creditorName: string;
  readonly creditorIban: string;
  readonly creditorBic?: string;
  /** What is paid for the bill: its balance less the discount taken. */
  readonly amount: Money;
  /** The early payment discount the payment takes. */
  readonly discount: Money;
  readonly endToEndId: string;
  readonly remittance?: string;
  readonly status: PaymentBatchItemStatus;
}

/**
 * A batch of supplier bills paid from one bank account. It is a draft until
 * `postPaymentBatch`, posted (paid, pending the bank) until its bank
 * transaction is matched, then reconciled.
 */
export interface PaymentBatch {
  readonly id: string;
  readonly organizationId: string;
  readonly accountId: string;
  readonly reference: string;
  /** The SEPA MsgId of the file. */
  readonly messageId: string;
  readonly dueBy: Temporal.PlainDate;
  readonly executionOn: Temporal.PlainDate;
  readonly total: Money;
  readonly itemCount: number;
  readonly status: PaymentBatchStatus;
  /** The bank transaction that reconciled it. */
  readonly transactionId?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly postedAt?: Temporal.Instant;
  readonly reconciledAt?: Temporal.Instant;
  readonly items: readonly PaymentBatchItem[];
}

/** The bank details of a supplier a batch pays. */
export interface PaymentBatchCreditor {
  readonly name: string;
  readonly iban: string;
  readonly bic?: string;
}

/** What `createPaymentBatch` selects and who it pays. */
export interface PaymentBatchInput {
  readonly accountId: string;
  /** Bills due by this day, or whose early payment discount ends by it. */
  readonly dueBy: BankDate;
  /** The day the bank executes the payments. Default: today. */
  readonly executionOn?: BankDate;
  readonly reference?: string;
  /** Pay only these bills; one that needs approval refuses the batch. */
  readonly invoiceIds?: readonly string[];
  /** The bank details per supplier (the party id of the bill). */
  readonly creditors: Readonly<Record<string, PaymentBatchCreditor>>;
}

/** The parties of a SEPA file that the batch doesn't hold. */
export interface SepaExportOptions {
  /** The account holder's name. Default: the bank account's name. */
  readonly debtorName?: string;
  /** The initiating party. Default: the debtor. */
  readonly initiatingPartyName?: string;
}

/** The link of a bank account to a feed provider (`bank_connections`). */
export interface BankConnection {
  readonly id: string;
  readonly organizationId: string;
  readonly accountId: string;
  /** The provider's name, such as `ponto`. */
  readonly provider: string;
  /** The provider's id of the account. */
  readonly providerRef: string;
  /**
   * Names the provider's tokens in a credential provider. Left out of what
   * `notifyExpiringConsents` returns.
   */
  readonly credentialRef?: CredentialRef;
  /** When the holder's consent ends. */
  readonly consentExpiresAt?: Temporal.Instant;
  /** When `bank_connection.renewal_requested` went out for this consent. */
  readonly renewalNotifiedAt?: Temporal.Instant;
  /** Where an interrupted sync resumes; absent when the last sync finished. */
  readonly cursor?: string;
  readonly lastSyncedAt?: Temporal.Instant;
  readonly status: "active" | "expired" | "revoked";
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** What `finishLink` returns. */
export interface BankLinkFinished {
  readonly connection: BankConnection;
  /** Every account the holder shared, with the one that is now linked. */
  readonly accounts: readonly BankFeedAccount[];
}

/** What `syncConnection` imported. */
export interface BankConnectionSync {
  /** The statement the pages went into; absent when the feed had nothing. */
  readonly statement?: BankStatement;
  readonly pages: number;
  /** Transactions added; the rest were seen before. */
  readonly imported: number;
  readonly skipped: number;
}

export interface BankFeedSync {
  /** The provider's account id. */
  readonly accountRef: string;
  /** Read the transactions booked on or after this day. */
  readonly since: BankDate;
}

/** An unmatched transaction and the invoice it most likely pays. */
export interface BankReviewItem {
  readonly transaction: BankTransaction;
  readonly suggestion?: BankMatchSuggestion;
}

/** What `autoMatch` did with a transaction. */
export interface BankAutoMatch {
  /** The transaction as it stands: matched when the plan booked it. */
  readonly transaction: BankTransaction;
  readonly plan: BankMatchPlan;
}

const bestInvoice = (
  suggestions: readonly BankMatchSuggestion[],
  minScore: number,
): BankMatchSuggestion | undefined =>
  suggestions.find(
    (suggestion) =>
      suggestion.targetType === "invoice" && suggestion.score >= minScore,
  );

export interface Banking<
  F extends object = Record<never, never>,
> extends BankReads {
  saveAccount(input: {
    input: BankAccountInput<F>;
    accountId?: string | undefined;
  }): AsyncResult<BankAccount<F>>;
  /**
   * One keyset page of bank accounts by name. `filters` takes `currency` as a
   * list and `archived` as `["true"]` for the archived ones; `q` searches the
   * name, IBAN and holder. The organization comes from `organizationId` or
   * `options.tenant`.
   */
  accountPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<BankAccount<F>>>;
  /** The values of the `currency` facet and how many accounts hold each. */
  accountFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many accounts match the page's filters. */
  accountCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /**
   * Imports a statement, a parsed file or a feed page. A transaction whose
   * `externalId` the account has seen is skipped, so importing twice adds
   * nothing.
   */
  importStatement(input: {
    accountId: string;
    statement: BankStatementInput;
  }): AsyncResult<BankStatementImport>;
  statements(accountId: string): AsyncResult<readonly BankStatement[]>;
  transactions(
    input: { accountId: string } & BankTransactionListOptions,
  ): AsyncResult<readonly BankTransaction[]>;
  getTransaction(
    transactionId: string,
  ): AsyncResult<BankTransaction | undefined>;
  /**
   * Open invoices the transaction may pay, best first: by structured reference
   * (ISO 11649 or a Dutch betalingskenmerk), the invoice number in the
   * remittance, the open amount and the counterparty's IBAN.
   */
  suggestMatches(
    transactionId: string,
  ): AsyncResult<readonly BankMatchSuggestion[]>;
  /**
   * Matches the transaction to invoices, posted journal entries or expense
   * reports. An invoice match records an invoice payment. The amounts add up to
   * the transaction's, or it fails with `BANK_TRANSACTION_MATCH_INVALID`.
   */
  match(input: {
    transactionId: string;
    matches: readonly BankMatchInput[];
  }): AsyncResult<BankTransaction>;
  /**
   * The unmatched transactions of an account (newest first, `limit` default 20)
   * each with the best open invoice it may pay, from `suggestMatches`. One read
   * per transaction runs behind it, so the reconciliation page reads once.
   * `suggestion` is missing when nothing scored.
   */
  reviewQueue(input: {
    accountId: string;
    limit?: number | undefined;
  }): AsyncResult<readonly BankReviewItem[]>;
  /**
   * Matches the transaction to its best open invoice, when that invoice scored
   * at least `minScore` (default 1). Without a candidate it fails with
   * `BANK_NO_MATCH` and changes nothing.
   */
  acceptBestMatch(input: {
    transactionId: string;
    minScore?: number | undefined;
  }): AsyncResult<BankTransaction>;
  /**
   * Books the transaction on the invoices `planBankMatch` finds, when the
   * evidence is strong enough: the amount plus the invoice number or a date
   * near the due date, never the amount alone, and one payment may cover
   * several invoices that add up to it. Otherwise nothing changes and the plan
   * says why a person has to look. Needs `bank.reconcile`.
   */
  autoMatch(input: {
    transactionId: string;
    policy?: BankMatchPolicy | undefined;
  }): AsyncResult<BankAutoMatch>;
  /** Undoes the matches: invoice payments are refunded, a rule's entry reversed. */
  unmatch(transactionId: string): AsyncResult<BankTransaction>;
  /** `false` puts an ignored transaction back as unmatched. */
  ignore(input: {
    transactionId: string;
    ignored?: boolean | undefined;
  }): AsyncResult<BankTransaction>;
  saveRule(input: {
    input: BankRuleInput;
    ruleId?: string | undefined;
  }): AsyncResult<BankRule>;
  rules(): AsyncResult<readonly BankRule[]>;
  deleteRule(ruleId: string): AsyncResult<void>;
  /** Runs the active rules over the account's unmatched transactions. */
  applyRules(accountId: string): AsyncResult<BankRuleRun>;
  reconciliation(input: {
    accountId: string;
    asOf?: BankDate | undefined;
  }): AsyncResult<BankReconciliation>;
  /**
   * Selects the approved open supplier bills due by a date into a draft payment
   * batch of one bank account. A bill whose early payment discount is still
   * open on the execution day is paid less the discount. Fails with
   * `PAYMENT_BATCH_EMPTY` when nothing qualifies and with
   * `PAYMENT_BATCH_CREDITOR_MISSING` for a supplier without bank details.
   */
  createPaymentBatch(input: PaymentBatchInput): AsyncResult<PaymentBatch>;
  /**
   * One keyset page of payment batches, newest first. `filters` takes `status`,
   * `accountId` and `currency` as lists; `q` searches the reference and message
   * id. The organization comes from `organizationId` or `options.tenant`.
   */
  batchPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<PaymentBatch>>;
  /**
   * The values of each facet (`status`, `currency`) and how many batches hold
   * each.
   */
  batchFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many batches match the page's filters. */
  batchCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  getPaymentBatch(batchId: string): AsyncResult<PaymentBatch>;
  /**
   * Posts a draft batch: its bills count as paid, pending the bank. Matching
   * the bank transaction with a `payment_batch` target records the payments.
   * Fails with `PAYMENT_BATCH_APPROVAL_REQUIRED` for a bill still waiting for
   * approval.
   */
  postPaymentBatch(batchId: string): AsyncResult<PaymentBatch>;
  /**
   * `createPaymentBatch`, then `postPaymentBatch`, and with `sepa` the SEPA
   * file, in one database call and one transaction (ADR 1235). A bill that
   * needs approval refuses the post and rolls the batch back. The TypeScript
   * hooks of the single steps do not fire, the hook of `payBatch` does.
   */
  payBatch(
    input: PaymentBatchInput & { sepa?: SepaExportOptions | undefined },
  ): AsyncResult<{ batch: PaymentBatch; sepa: string | null }>;
  /** Cancels a draft or posted batch and frees its bills. */
  cancelPaymentBatch(batchId: string): AsyncResult<PaymentBatch>;
  /**
   * The batch as a SEPA credit transfer file (ISO 20022 pain.001.001.09),
   * written from the bank account's name, IBAN and BIC. Only euro batches.
   */
  exportSepaCreditTransfer(
    input: { batchId: string } & SepaExportOptions,
  ): AsyncResult<string>;
  /**
   * Starts linking a bank account to a provider: returns the consent URL to
   * redirect the holder to. `credentialRef` is where the provider stores its
   * tokens; bind it to the organization with `tenantCredentialRef`. Nothing is
   * saved until `finishLink`.
   */
  startLink(input: {
    provider: BankFeedProvider;
    credentialRef: CredentialRef;
    redirectUri: string;
    state?: string;
  }): AsyncResult<BankLinkStart>;
  /**
   * Finishes a consent from the callback and saves the connection of
   * `accountId`. When the holder shared several accounts, `accountRef` picks
   * one, or it fails with `BANK_LINK_ACCOUNT_AMBIGUOUS`. Finishing a renewal
   * uses the same call: the new consent end clears the renewal notice.
   */
  finishLink(input: {
    accountId: string;
    provider: BankFeedProvider;
    credentialRef: CredentialRef;
    callback: URL | string;
    session: string;
    state: string;
    accountRef?: string;
  }): AsyncResult<BankLinkFinished>;
  /**
   * Starts a new consent for the account's connection; finish it with
   * `finishLink`.
   */
  renewConsent(input: {
    accountId: string;
    provider: BankFeedProvider;
    redirectUri: string;
    state?: string;
  }): AsyncResult<BankLinkStart>;
  /** The account's connection, or undefined. Needs the permission to import. */
  connection(accountId: string): AsyncResult<BankConnection | undefined>;
  /** Removes the connection; revoke its credential in the provider's store too. */
  disconnect(accountId: string): AsyncResult<void>;
  /**
   * Reads the connection's pages (newest first) and imports them, keeping the
   * cursor after each page so an interrupted sync resumes. A transaction the
   * account already holds, from a feed or a statement file, is skipped (see
   * `importStatement`). Without `since`, it reads back `overlapDays` (default 7)
   * before the last sync, or the whole feed on the first. Fails with
   * `BANK_CONSENT_EXPIRED` once the consent has ended.
   */
  syncConnection(input: {
    accountId: string;
    provider: BankFeedProvider;
    since?: BankDate;
    overlapDays?: number;
    /** Pages read before the sync stops with an error. Default 200. */
    maxPages?: number;
  }): AsyncResult<BankConnectionSync>;
  /**
   * Records `bank_connection.renewal_requested` for each active connection
   * whose consent ends within `withinDays` (default 14), once per consent, and
   * marks ended ones `expired`. Run it on a schedule as the service role.
   * Returns the connections it announced.
   */
  notifyExpiringConsents(input?: {
    withinDays?: number;
  }): AsyncResult<readonly BankConnection[]>;
  /**
   * Reads the statement files a delivery service holds (CODA, MT940 or
   * CAMT.053, `since` a day) and imports their statements into the account,
   * then acknowledges each file. A statement for another IBAN than `iban` is
   * left out. A transaction the account already holds, from a feed or an
   * earlier file, is skipped, so a file delivered twice adds nothing. A file
   * that can't be read stops the sync with `BANK_FILE_INVALID` and stays
   * unacknowledged.
   */
  syncDelivery(input: {
    accountId: string;
    delivery: BankFileDelivery;
    since?: BankDate;
    /** Only import statements for this IBAN. */
    iban?: string;
    /** Pages read before the sync stops with an error. Default 200. */
    maxPages?: number;
    /** The `fast-xml-parser` module for camt.053 files in a bundled app. */
    xmlParser?: XmlParserModule;
  }): AsyncResult<BankDeliverySync>;
  /** Reads a bank feed's transactions since a day and imports them. */
  syncFeed(input: {
    accountId: string;
    feed: BankFeed;
    sync: BankFeedSync;
  }): AsyncResult<BankStatementImport>;
}

export interface BankingOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the bank accounts' extra columns (columns the app's
   * schema files add to the table), keyed by database name.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Banking<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/**
 * Bank accounts, imported statements and their reconciliation against invoices,
 * journal entries and expense reports. Reads through the banking block's
 * functions.
 */
export function createBanking<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: BankingOptions<S>): Banking<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const transaction = (fn: string) => (value: unknown) =>
    transactionOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "bank account fields",
  );

  const accountList = entityList<BankAccount, TenantOption>({
    entity: "bank account",
    surface: bankAccountListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_bank_accounts",
    rowOf: (row, fn) => accountOf(row, fn),
  });

  const batchList = entityList<PaymentBatch, TenantOption>({
    entity: "payment batch",
    surface: paymentBatchListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_payment_batches",
    rowOf: (row, fn) => batchOf(row, fn),
  });

  // A SEPA file can name an archived account, so it reads them all, unpaged.
  const everyAccount = (): AsyncResult<readonly BankAccount[]> =>
    tenant().andThen((organizationId) =>
      call(
        "list_bank_accounts",
        { tenant: organizationId, include_archived: true },
        (value) =>
          recordsOf(value, "list_bank_accounts").map((row) =>
            accountOf(row, "list_bank_accounts"),
          ),
      ),
    );

  const client: Banking<F> = {
    saveAccount: ({ input: { fields: extra, ...input }, accountId }) =>
      tenant().andThen((organizationId) =>
        fields
          .args(extra)
          .andThen((checked) =>
            call(
              "upsert_bank_account",
              {
                tenant: organizationId,
                input: defined({ ...input, fields: checked }),
                account_id: accountId ?? null,
              },
              (value) => accountOf(value, "upsert_bank_account"),
            ).andThen(fields.row),
          ),
      ),
    accountPage: (page = {}) =>
      accountList
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    accountFacets: (facets = {}) => accountList.facets(facets),
    accountCount: (count = {}) => accountList.count(count),
    importStatement: ({ accountId, statement }) =>
      call(
        "import_bank_statement",
        { account_id: accountId, statement: statementArg(statement) },
        (value) => importOf(value, "import_bank_statement"),
      ),
    statements: (accountId) =>
      call("list_bank_statements", { account_id: accountId }, (value) =>
        recordsOf(value, "list_bank_statements").map((row) =>
          statementOf(row, "list_bank_statements"),
        ),
      ),
    transactions: ({ accountId, ...list }) =>
      call(
        "list_bank_transactions",
        {
          account_id: accountId,
          filter: defined({
            status: list.status,
            since: dateText(list.since),
            until: dateText(list.until),
            limit: list.limit,
            after: list.after,
          }),
        },
        (value) =>
          recordsOf(value, "list_bank_transactions").map((row) =>
            transactionOf(row, "list_bank_transactions"),
          ),
      ),
    getTransaction: (transactionId) =>
      call("get_bank_transaction", { transaction_id: transactionId }, (value) =>
        value === null
          ? undefined
          : transactionOf(value, "get_bank_transaction"),
      ),
    suggestMatches: (transactionId) =>
      call("suggest_bank_matches", { transaction_id: transactionId }, (value) =>
        recordsOf(value, "suggest_bank_matches").map((row) =>
          suggestionOf(row, "suggest_bank_matches"),
        ),
      ),
    match: ({ transactionId, matches }) =>
      call(
        "match_bank_transaction",
        {
          transaction_id: transactionId,
          matches: matches.map((item) =>
            defined({
              targetType: item.targetType,
              targetId: item.targetId,
              amount:
                item.amount === undefined ? undefined : amountText(item.amount),
            }),
          ),
        },
        transaction("match_bank_transaction"),
      ),
    unmatch: (transactionId) =>
      call(
        "unmatch_bank_transaction",
        { transaction_id: transactionId },
        transaction("unmatch_bank_transaction"),
      ),
    ignore: ({ transactionId, ignored = true }) =>
      call(
        "ignore_bank_transaction",
        { transaction_id: transactionId, ignored },
        transaction("ignore_bank_transaction"),
      ),
    saveRule: ({ input, ruleId }) =>
      tenant().andThen((organizationId) =>
        call(
          "upsert_bank_rule",
          {
            tenant: organizationId,
            input: defined({ ...input }),
            rule_id: ruleId ?? null,
          },
          (value) => ruleOf(value, "upsert_bank_rule"),
        ),
      ),
    rules: () =>
      tenant().andThen((organizationId) =>
        call("list_bank_rules", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_bank_rules").map((row) =>
            ruleOf(row, "list_bank_rules"),
          ),
        ),
      ),
    deleteRule: (ruleId) =>
      call("delete_bank_rule", { rule_id: ruleId }, () => undefined),
    applyRules: (accountId) =>
      call("apply_bank_rules", { account_id: accountId }, (value) => {
        const row = recordOf(value, "apply_bank_rules");

        return {
          matched: Number(row["matched"]),
          ignored: Number(row["ignored"]),
        };
      }),
    ...bankReads(call, transaction("reconcile_bank_account")),
    reconciliation: ({ accountId, asOf }) =>
      call(
        "bank_reconciliation_status",
        { account_id: accountId, as_of: dateText(asOf) ?? null },
        (value) => reconciliationOf(value, "bank_reconciliation_status"),
      ),
    createPaymentBatch: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_payment_batch",
          {
            tenant: organizationId,
            input: defined({
              accountId: input.accountId,
              dueBy: dateText(input.dueBy),
              executionOn: dateText(input.executionOn),
              reference: input.reference,
              invoiceIds: input.invoiceIds,
              creditors: input.creditors,
            }),
          },
          (value) => batchOf(value, "create_payment_batch"),
        ),
      ),
    batchPage: (page = {}) => batchList.page(page),
    batchFacets: (facets = {}) => batchList.facets(facets),
    batchCount: (count = {}) => batchList.count(count),
    getPaymentBatch: (batchId) =>
      call("get_payment_batch", { batch_id: batchId }, (value) =>
        batchOf(value, "get_payment_batch"),
      ),
    payBatch: ({ sepa, ...input }) =>
      tenant().andThen((organizationId) =>
        call(
          "pay_payment_batch",
          {
            tenant: organizationId,
            input: defined({
              accountId: input.accountId,
              dueBy: dateText(input.dueBy),
              executionOn: dateText(input.executionOn),
              reference: input.reference,
              invoiceIds: input.invoiceIds,
              creditors: input.creditors,
            }),
            with_accounts: sepa !== undefined,
          },
          (value) => {
            const row = recordOf(value, "pay_payment_batch");

            return {
              batch: batchOf(row["batch"], "pay_payment_batch"),
              accounts: recordsOf(row["accounts"], "pay_payment_batch").map(
                (account) => accountOf(account, "pay_payment_batch"),
              ),
            };
          },
        ).andThen<{ batch: PaymentBatch; sepa: string | null }>(
          ({ batch, accounts }) =>
            sepa === undefined
              ? AsyncResult.ok({ batch, sepa: null })
              : sepaFile(batch, accounts, sepa).map((file) => ({
                  batch,
                  sepa: file,
                })),
        ),
      ),
    postPaymentBatch: (batchId) =>
      call("post_payment_batch", { batch_id: batchId }, (value) =>
        batchOf(value, "post_payment_batch"),
      ),
    cancelPaymentBatch: (batchId) =>
      call("cancel_payment_batch", { batch_id: batchId }, (value) =>
        batchOf(value, "cancel_payment_batch"),
      ),
    exportSepaCreditTransfer: ({ batchId, ...sepa }) =>
      client
        .getPaymentBatch(batchId)
        .andThen((batch) =>
          everyAccount().andThen((accounts) => sepaFile(batch, accounts, sepa)),
        ),
    reviewQueue: ({ accountId, limit }) =>
      hooked
        .transactions({ accountId, status: "unmatched", limit: limit ?? 20 })
        .andThen((open) =>
          AsyncResult.from(async () => {
            const items: BankReviewItem[] = [];

            const found = await Promise.all(
              open.map((transaction) => hooked.suggestMatches(transaction.id)),
            );

            for (const [index, transaction] of open.entries()) {
              const suggestions = found[index];

              if (suggestions === undefined) {
                continue;
              }

              if (!suggestions.ok) {
                return suggestions;
              }

              const suggestion = bestInvoice(suggestions.data, 0);

              items.push(
                suggestion ? { transaction, suggestion } : { transaction },
              );
            }

            return ok(items);
          }),
        ),
    autoMatch: ({ transactionId, policy }) =>
      hooked.getTransaction(transactionId).andThen((found) => {
        if (found === undefined) {
          return AsyncResult.err<BankAutoMatch>(
            dbError("not_found", "no such bank transaction", {
              hint: "BANK_TRANSACTION_NOT_FOUND",
            }),
          );
        }

        const stored = found;

        if (stored.status !== "unmatched") {
          return AsyncResult.ok<BankAutoMatch>({
            transaction: stored,
            plan: {
              kind: "review",
              reason: "no_candidate",
              confidence: 0,
              suggestions: [],
            },
          });
        }

        return hooked.suggestMatches(transactionId).andThen((suggestions) => {
          const plan = planBankMatch(stored, suggestions, policy);

          return plan.kind === "auto"
            ? hooked
                .match({ transactionId, matches: plan.matches })
                .map((transaction) => ({ transaction, plan }))
            : AsyncResult.ok<BankAutoMatch>({ transaction: stored, plan });
        });
      }),
    acceptBestMatch: ({ transactionId, minScore }) =>
      hooked.suggestMatches(transactionId).andThen((suggestions) => {
        const best = bestInvoice(suggestions, minScore ?? 1);

        return best
          ? hooked.match({
              transactionId,
              matches: [{ targetType: "invoice", targetId: best.targetId }],
            })
          : AsyncResult.err<BankTransaction>(
              dbError("not_found", "no open invoice matches the transaction", {
                hint: "BANK_NO_MATCH",
              }),
            );
      }),
    syncDelivery: (input) => syncBankDelivery(client, input),
    syncFeed: ({ accountId, feed, sync }) =>
      AsyncResult.ok(bankFeedOf(feed))
        .andThen((checked) => checked.transactions(sync.accountRef, sync.since))
        .andThen((transactions) =>
          client.importStatement({
            accountId,
            statement: {
              reference: `${feed.name}:${sync.accountRef}:${String(sync.since)}`,
              fromOn: sync.since,
              format: "feed",
              transactions,
            },
          }),
        ),
    startLink: ({ provider, credentialRef, redirectUri, state }) =>
      AsyncResult.ok(bankFeedProviderOf(provider)).andThen((checked) =>
        checked.startLink({
          credentialRef,
          redirectUri,
          ...(state === undefined ? {} : { state }),
        }),
      ),
    connection: (accountId) =>
      call("get_bank_connection", { account_id: accountId }, (value) =>
        value === null ? undefined : connectionOf(value, "get_bank_connection"),
      ),
    disconnect: (accountId) =>
      call(
        "delete_bank_connection",
        { account_id: accountId },
        () => undefined,
      ),
    notifyExpiringConsents: (input = {}) =>
      call(
        "notify_bank_consents",
        { within_days: input.withinDays ?? 14 },
        (value) =>
          recordsOf(value, "notify_bank_consents").map((row) =>
            connectionOf(row, "notify_bank_consents"),
          ),
      ),
    renewConsent: ({ accountId, provider, redirectUri, state }) =>
      AsyncResult.from(async () => {
        const checked = bankFeedProviderOf(provider);
        const found = await ownConnection(accountId, checked);

        if (!found.ok) {
          return found;
        }

        return checked.renewConsent({
          connection: {
            providerRef: found.data.providerRef,
            credentialRef: found.data.credentialRef,
          },
          redirectUri,
          ...(state === undefined ? {} : { state }),
        });
      }),
    finishLink: ({
      accountId,
      provider,
      credentialRef,
      callback,
      session,
      state,
      accountRef,
    }) =>
      bankFeedProviderOf(provider)
        .finishLink({ credentialRef, callback, session, state })
        .andThen((link) => {
          const chosen =
            accountRef === undefined
              ? link.accounts.length === 1
                ? link.accounts[0]
                : undefined
              : link.accounts.find((each) => each.ref === accountRef);

          if (chosen === undefined) {
            return AsyncResult.err<BankLinkFinished>(
              dbError(
                "invalid_request",
                accountRef === undefined
                  ? `The holder shared ${link.accounts.length} accounts: pass accountRef`
                  : `The consent does not cover account "${accountRef}"`,
                { hint: "BANK_LINK_ACCOUNT_AMBIGUOUS" },
              ),
            );
          }

          return call(
            "upsert_bank_connection",
            {
              account_id: accountId,
              connection: {
                provider: provider.name,
                providerRef: chosen.ref,
                credentialRef: link.credentialRef,
                consentExpiresAt: link.consentExpiresAt,
                cursor: null,
                status: "active",
              },
            },
            (value) => connectionOf(value, "upsert_bank_connection"),
          ).map((connection) => ({ connection, accounts: link.accounts }));
        }),
    syncConnection: ({ accountId, provider, since, overlapDays, maxPages }) =>
      AsyncResult.from(async () => {
        const checked = bankFeedProviderOf(provider);
        const found = await ownConnection(accountId, checked);

        if (!found.ok) {
          return found;
        }

        const connection = found.data;

        if (
          connection.status !== "active" ||
          (connection.consentExpiresAt !== undefined &&
            connection.consentExpiresAt.epochMilliseconds <= Date.now())
        ) {
          return err(
            dbError("forbidden", "The bank consent has ended: renew it", {
              hint: "BANK_CONSENT_EXPIRED",
            }),
          );
        }

        const from =
          since ??
          (connection.lastSyncedAt === undefined
            ? undefined
            : connection.lastSyncedAt
                .toZonedDateTimeISO("UTC")
                .toPlainDate()
                .subtract({ days: overlapDays ?? 7 }));

        const reference = `${checked.name}:${connection.providerRef}:${from === undefined ? "all" : String(from)}`;
        const limit = maxPages ?? 200;
        let cursor = connection.cursor;
        let statement: BankStatement | undefined;
        let imported = 0;
        let skipped = 0;
        let pages = 0;

        for (;;) {
          if (pages >= limit) {
            return err(
              dbError(
                "unexpected",
                "The provider returned more pages than allowed",
                { hint: "BANK_FEED_PAGES_EXCEEDED" },
              ),
            );
          }

          const page = await checked.transactions({
            connection: {
              providerRef: connection.providerRef,
              credentialRef: connection.credentialRef,
            },
            ...(from === undefined ? {} : { since: from }),
            ...(cursor === undefined ? {} : { cursor }),
          });

          if (!page.ok) {
            return page;
          }

          pages += 1;

          if (page.data.transactions.length > 0) {
            const done = await client.importStatement({
              accountId,
              statement: {
                reference,
                ...(from === undefined ? {} : { fromOn: from }),
                format: "feed",
                transactions: page.data.transactions,
              },
            });

            if (!done.ok) {
              return done;
            }

            statement = done.data.statement;
            imported += done.data.imported;
            skipped += done.data.skipped;
          }

          cursor = page.data.nextCursor;

          const saved = await call(
            "upsert_bank_connection",
            {
              account_id: accountId,
              connection:
                cursor === undefined
                  ? { cursor: null, lastSyncedAt: new Date().toISOString() }
                  : { cursor },
            },
            (value) => connectionOf(value, "upsert_bank_connection"),
          );

          if (!saved.ok) {
            return saved;
          }

          if (cursor === undefined) {
            return ok({
              ...(statement === undefined ? {} : { statement }),
              pages,
              imported,
              skipped,
            });
          }
        }
      }),
  };

  /** The account's connection, checked to belong to `provider` and to be usable. */
  const ownConnection = (
    accountId: string,
    provider: BankFeedProvider,
  ): AsyncResult<BankConnection & { readonly credentialRef: CredentialRef }> =>
    client.connection(accountId).andThen((found) => {
      if (found === undefined) {
        return AsyncResult.err(
          dbError("not_found", "The bank account has no bank connection", {
            hint: "BANK_CONNECTION_NOT_FOUND",
          }),
        );
      }

      if (
        found.provider !== provider.name ||
        found.credentialRef === undefined
      ) {
        return AsyncResult.err(
          dbError(
            "invalid_request",
            `The bank account is connected through "${found.provider}", not "${provider.name}"`,
            { hint: "BANK_CONNECTION_PROVIDER_MISMATCH" },
          ),
        );
      }

      return AsyncResult.ok({ ...found, credentialRef: found.credentialRef });
    });

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Banking<F> = withBlockHooks(client, options.hooks, {
    block: "banking",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
