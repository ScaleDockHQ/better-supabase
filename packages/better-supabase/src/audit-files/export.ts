import type {
  AuditAccount,
  AuditAccountType,
  AuditBooks,
  AuditEntry,
  AuditFileAdapter,
  AuditHeader,
  AuditJournal,
  AuditJournalType,
  AuditOpeningBalance,
  AuditParty,
  AuditTaxCode,
  AuditWarning,
} from "./model.ts";

import { SPEC_PINS } from "../core/spec-pins.ts";
import { temporal } from "../core/temporal-required.ts";
import { AuditFileError } from "./model.ts";
import { xafVatRate } from "./xaf4.ts";

type Outcome<T> = PromiseLike<
  | { readonly ok: true; readonly data: T }
  | { readonly ok: false; readonly error: { readonly message: string } }
>;

/** One account of the chart, as an export reads it. */
interface AuditLedgerAccount {
  readonly id: string;
  readonly code: string;
  readonly name: string;
  readonly type: AuditAccountType;
  readonly active: boolean;
}

/** One keyset page of the chart. */
interface AuditLedgerPage {
  readonly items: readonly AuditLedgerAccount[];
  /** Opaque: goes back as `after` for the next page. */
  readonly nextCursor: string | null;
}

/** One posted entry of the journal listing, as an export reads it. */
interface AuditLedgerEntry {
  readonly id: string;
  readonly number?: string | undefined;
  readonly entryDate: Temporal.PlainDate;
  readonly reference?: string | undefined;
  readonly memo?: string | undefined;
  readonly lines: readonly {
    readonly accountCode: string;
    readonly debit: bigint;
    readonly credit: bigint;
    readonly taxAmount: bigint;
    readonly partyId?: string | undefined;
    readonly description?: string | undefined;
  }[];
}

/**
 * The ledger reads an export needs. The `accounting` client fits as is:
 * `accountPage`, `journalListing` and `openingBalances`.
 */
export interface AuditLedgerSource {
  accountPage(input: {
    organizationId: string;
    after?: string;
    limit?: number;
  }): Outcome<AuditLedgerPage>;
  journalListing(input: {
    readonly organizationId: string;
    readonly since: Temporal.PlainDate;
    readonly until: Temporal.PlainDate;
  }): Outcome<{
    readonly journals: readonly {
      readonly code: string;
      readonly name: string;
      readonly type: string;
      readonly entries: readonly AuditLedgerEntry[];
    }[];
  }>;
  openingBalances(input: {
    organizationId: string;
    fiscalYear: number;
  }): Outcome<{
    readonly posted: boolean;
    readonly balances: readonly {
      readonly accountId: string;
      readonly partyId?: string | undefined;
      readonly amount: bigint;
      /** `imported` rows are the ones the opening entry posts. */
      readonly source?: string | undefined;
    }[];
  }>;
  /** The RGS code per account, which an XAF 4.0 file carries when it is known. */
  rgsMappings?(
    organizationId: string,
  ): Outcome<
    readonly { readonly accountCode: string; readonly rgsCode: string }[]
  >;
}

/**
 * The period to export: the fiscal `year`, which is the calendar year unless
 * `from` and `to` say otherwise.
 */
export interface AuditSelection {
  readonly year: number;
  readonly from?: Temporal.PlainDate;
  readonly to?: Temporal.PlainDate;
}

export interface ExportAuditFileOptions {
  readonly organizationId: string;
  /** The company the ledger belongs to; the ledger does not hold it. */
  readonly company: AuditHeader["company"];
  /** ISO 4217 code of the functional currency. */
  readonly currency: string;
  /**
   * The fiscal year, as `{ year }` for the calendar year or with `from` and
   * `to` for another year or a part of one.
   */
  readonly selection: AuditSelection;
  /** Customers and suppliers to write; the ledger keeps none itself. */
  readonly parties?: readonly AuditParty[];
  readonly taxCodes?: readonly AuditTaxCode[];
  readonly software?: AuditHeader["software"];
  /**
   * The release of the Dutch reference chart (RGS) the accounts map to, such as
   * `3.7`; the ledger holds the codes but not their release.
   */
  readonly rgsVersion?: string;
}

export interface ExportAuditFileResult {
  readonly xml: string;
  readonly books: AuditBooks;
  /** What the file could not carry; never empty by accident. */
  readonly warnings: readonly AuditWarning[];
}

const JOURNAL_TYPES: readonly AuditJournalType[] = [
  "sales",
  "purchase",
  "bank",
  "cash",
  "general",
];

const journalType = (value: string): AuditJournalType =>
  JOURNAL_TYPES.find((type) => type === value) ?? "general";

async function read<T>(outcome: Outcome<T>, what: string): Promise<T> {
  const result = await outcome;

  if (!result.ok) {
    throw new AuditFileError(
      "AUDIT_FILE_INVALID",
      `reading ${what} failed: ${result.error.message}`,
    );
  }

  return result.data;
}

/** Every live account of the chart, read a page of 200 at a time. */
async function readAccounts(
  source: AuditLedgerSource,
  organizationId: string,
): Promise<readonly AuditLedgerAccount[]> {
  const accounts: AuditLedgerAccount[] = [];
  let after: string | null = null;

  do {
    const page: AuditLedgerPage = await read(
      source.accountPage({
        organizationId,
        limit: 200,
        ...(after === null ? {} : { after }),
      }),
      "the accounts",
    );

    accounts.push(...page.items);
    after = page.nextCursor;
  } while (after !== null);

  return accounts;
}

const balanceKey = (
  account: string | undefined,
  party: string | undefined,
  amount: bigint,
): string => `${account ?? ""}/${party ?? ""}/${String(amount)}`;

/**
 * Whether an entry is the posted opening entry of the year: dated on its first
 * day, with a line for every saved opening balance and no other.
 */
function isOpeningEntry(
  entry: AuditLedgerEntry,
  firstDay: string,
  balances: readonly string[],
): boolean {
  return (
    entry.entryDate.toString() === firstDay &&
    entry.lines.length === balances.length &&
    entry.lines
      .map((line) =>
        balanceKey(line.accountCode, line.partyId, line.debit - line.credit),
      )
      .toSorted()
      .every((key, index) => key === balances[index])
  );
}

interface LedgerBooks {
  readonly books: AuditBooks;
  readonly warnings: readonly AuditWarning[];
}

/**
 * Reads the books. With `separateOpening`, a posted opening entry leaves its
 * journal and comes back as opening balances.
 */
async function readBooks(
  source: AuditLedgerSource,
  options: ExportAuditFileOptions,
  separateOpening: boolean,
): Promise<LedgerBooks> {
  const { PlainDate } = temporal();
  const { selection } = options;
  const warnings: AuditWarning[] = [];

  const from =
    selection.from ??
    PlainDate.from({ year: selection.year, month: 1, day: 1 });

  const to =
    selection.to ??
    PlainDate.from({ year: selection.year, month: 12, day: 31 });

  const [accounts, listing, opening, mappings] = await Promise.all([
    readAccounts(source, options.organizationId),
    read(
      source.journalListing({
        organizationId: options.organizationId,
        since: from,
        until: to,
      }),
      "the journal listing",
    ),
    read(
      source.openingBalances({
        organizationId: options.organizationId,
        fiscalYear: selection.year,
      }),
      "the opening balances",
    ),
    source.rgsMappings === undefined
      ? []
      : read(source.rgsMappings(options.organizationId), "the RGS mapping"),
  ]);

  const codeOf = new Map(accounts.map((account) => [account.id, account.code]));

  const rgsOf = new Map(
    mappings.map((mapping) => [mapping.accountCode, mapping.rgsCode]),
  );

  const openingBalances: AuditOpeningBalance[] = [];

  const posted = opening.balances
    .filter((balance) => balance.source !== "carried")
    .map((balance) =>
      balanceKey(
        codeOf.get(balance.accountId),
        balance.partyId,
        balance.amount,
      ),
    )
    .toSorted();

  const openingEntry =
    separateOpening && opening.posted
      ? listing.journals
          .flatMap((journal) => journal.entries)
          .find((entry) => isOpeningEntry(entry, from.toString(), posted))
      : undefined;

  if (
    opening.posted &&
    opening.balances.length > 0 &&
    openingEntry === undefined
  ) {
    warnings.push({
      code: "AUDIT_EXPORT_OMITTED",
      message:
        "the opening balances of the year are posted as an entry, so they are in the journals and not repeated as opening balances",
      count: opening.balances.length,
    });
  } else {
    for (const balance of opening.balances) {
      const accountCode = codeOf.get(balance.accountId);

      if (accountCode === undefined) {
        throw new AuditFileError(
          "AUDIT_FILE_INVALID",
          `an opening balance names account ${balance.accountId}, which is not an account of the organization`,
        );
      }

      openingBalances.push({
        fiscalYear: selection.year,
        accountCode,
        ...(balance.partyId === undefined
          ? {}
          : { partyCode: balance.partyId }),
        amount: balance.amount,
      });
    }
  }

  const journals: AuditJournal[] = [];
  const entries: AuditEntry[] = [];

  for (const journal of listing.journals) {
    journals.push({
      code: journal.code,
      name: journal.name,
      type: journalType(journal.type),
    });

    for (const entry of journal.entries) {
      if (entry === openingEntry) {
        continue;
      }

      entries.push({
        journalCode: journal.code,
        id: entry.number ?? entry.id,
        date: entry.entryDate.toString(),
        ...(entry.memo === undefined ? {} : { description: entry.memo }),
        ...(entry.reference === undefined
          ? {}
          : { reference: entry.reference }),
        lines: entry.lines.map((line) => ({
          accountCode: line.accountCode,
          debit: line.debit,
          credit: line.credit,
          ...(line.description === undefined
            ? {}
            : { description: line.description }),
          ...(line.partyId === undefined ? {} : { partyCode: line.partyId }),
          ...(line.taxAmount === 0n ? {} : { taxAmount: line.taxAmount }),
        })),
      });
    }
  }

  const books: AuditBooks = {
    header: {
      fiscalYear: selection.year,
      startDate: from.toString(),
      endDate: to.toString(),
      currency: options.currency,
      company: options.company,
      ...(options.software === undefined ? {} : { software: options.software }),
      ...(options.rgsVersion === undefined
        ? {}
        : { rgsVersion: options.rgsVersion }),
    },
    accounts: accounts
      .filter((account) => account.active)
      .map((account): AuditAccount => {
        const rgsCode = rgsOf.get(account.code);

        return {
          code: account.code,
          name: account.name,
          type: account.type,
          ...(rgsCode === undefined ? {} : { rgsCode }),
        };
      }),
    parties: options.parties ?? [],
    taxCodes: options.taxCodes ?? [],
    journals,
    openingBalances,
    entries,
  };

  return { books, warnings };
}

/** Reads a fiscal year of the ledger as the books an adapter writes. */
export function booksFromLedger(
  source: AuditLedgerSource,
  options: ExportAuditFileOptions,
): Promise<LedgerBooks> {
  return readBooks(source, options, false);
}

/**
 * Writes a fiscal year of the ledger as an audit file. The opening balances
 * that are not yet posted travel as opening balances; posted entries travel in
 * their journals. XAF 4.0 wants every opening balance in its own element, so
 * there the posted opening entry leaves its journal.
 */
export async function exportAuditFile(
  adapter: AuditFileAdapter,
  source: AuditLedgerSource,
  options: ExportAuditFileOptions,
): Promise<ExportAuditFileResult> {
  const xaf4 = adapter.format === "XAF" && adapter.version === SPEC_PINS.xaf4;
  const { books, warnings } = await readBooks(source, options, xaf4);

  const merged = new Set(
    books.openingBalances
      .filter((balance) => balance.partyCode !== undefined)
      .map((balance) => balance.accountCode),
  );

  const all = [...warnings];

  if (merged.size > 0 && (adapter.format === "SAF-T" || xaf4)) {
    all.push({
      code: "AUDIT_OPENING_PARTY_MERGED",
      message: `opening balances of ${merged.size} accounts per customer or supplier were written per account`,
      count: merged.size,
    });
  }

  if (xaf4) {
    const rates = new Map(books.taxCodes.map((code) => [code.code, code]));

    const omitted = books.entries
      .flatMap((entry) => entry.lines)
      .filter(
        (line) =>
          line.taxAmount !== undefined && xafVatRate(line, rates) === undefined,
      ).length;

    if (omitted > 0) {
      all.push({
        code: "AUDIT_EXPORT_OMITTED",
        message: `${omitted} lines have a VAT amount without a VAT code and rate, which XAF ${SPEC_PINS.xaf4} needs, so the file leaves their VAT details out`,
        count: omitted,
      });
    }
  }

  return { xml: [...adapter.export(books)].join(""), books, warnings: all };
}
