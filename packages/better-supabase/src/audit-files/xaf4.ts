import type { AuditBooks, AuditJournalType, AuditTaxCode } from "./model.ts";

import { SPEC_PINS } from "../core/spec-pins.ts";
import { AuditFileError } from "./model.ts";
import { formatAmount, monthsBetween } from "./support.ts";
import { tag, wrap } from "./xml.ts";

/**
 * The target namespace of `XmlAuditfileFinancieel4.0.xsd`. The explanatory
 * notes in the same release print another one, but the schema and the test file
 * use this one and the tax authority validates against the schema.
 */
export const XAF_4_NAMESPACE: `http://www.odb.belastingdienst.nl/Belastingdienst/BCPP/1.1/structures/XmlauditfileXAF_${typeof SPEC_PINS.xaf4}` = `http://www.odb.belastingdienst.nl/Belastingdienst/BCPP/1.1/structures/XmlauditfileXAF_${SPEC_PINS.xaf4}`;

const ID_LENGTH = 35;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;

const JOURNAL_CODES: Readonly<Record<AuditJournalType, string>> = {
  sales: "S",
  purchase: "P",
  bank: "B",
  cash: "C",
  general: "M",
};

/** The characters as XML Schema counts them: code points, not UTF-16 units. */
const codePoints = (text: string): string[] => Array.from(text, (char) => char);

/** A description cut to the length the schema allows. */
const cut = (text: string, length: number): string =>
  codePoints(text).slice(0, length).join("");

/**
 * An identifier of at most 35 characters. A UUID has 36, so it loses its
 * hyphens; a longer one is refused, because a cut identifier can collide.
 */
function identifier(value: string, what: string): string {
  const id = UUID.test(value) ? value.replaceAll("-", "") : value;

  if (codePoints(id).length > ID_LENGTH) {
    throw new AuditFileError(
      "AUDIT_FILE_INVALID",
      `${what} "${value}" is longer than the ${ID_LENGTH} characters XAF ${SPEC_PINS.xaf4} allows`,
    );
  }

  return id;
}

const amount = (value: bigint): string =>
  formatAmount(value < 0n ? -value : value, 2);

const side = (value: bigint): string => (value < 0n ? "C" : "D");

/** Basis points as a percentage: 2100 is `21.00`. */
const percentage = (bps: number): string => formatAmount(BigInt(bps), 2);

/** A signed sum per key, in the order the keys first appear. */
function sums(
  rows: readonly (readonly [string, bigint])[],
): ReadonlyMap<string, bigint> {
  const totals = new Map<string, bigint>();

  for (const [key, value] of rows) {
    totals.set(key, (totals.get(key) ?? 0n) + value);
  }

  return totals;
}

/** Customers and suppliers by code; one that is both gets type `B`. */
function partiesOf(books: AuditBooks): string[] {
  const opening = sums(
    books.openingBalances.flatMap((row) =>
      row.partyCode === undefined ? [] : [[row.partyCode, row.amount] as const],
    ),
  );

  const byCode = Map.groupBy(books.parties, (party) => party.code);

  return [...byCode.values()].flatMap((rows) => {
    const [party] = rows;

    if (party === undefined) {
      return [];
    }

    const kinds = new Set(rows.map((row) => row.kind));
    const balance = opening.get(party.code);

    return [
      wrap("customerSupplier", [
        tag("custSupID", identifier(party.code, "the customer or supplier")),
        tag("custSupName", cut(party.name, 50)),
        tag("taxRegistrationCountry", party.country),
        tag("taxRegIdent", party.taxId),
        tag(
          "custSupTp",
          kinds.size > 1 ? "B" : party.kind === "customer" ? "C" : "S",
        ),
        ...(balance === undefined
          ? []
          : [tag("opBalDesc", amount(balance)), tag("opBalTp", side(balance))]),
      ]),
    ];
  });
}

function openingOf(books: AuditBooks): string {
  const rows = [
    ...sums(books.openingBalances.map((row) => [row.accountCode, row.amount])),
  ];

  const total = (pick: (value: bigint) => boolean): string =>
    amount(
      rows.reduce((sum, [, value]) => (pick(value) ? sum + value : sum), 0n),
    );

  // A file always has an opening balance, so one without rows is written too.
  return wrap("openingBalance", [
    tag("linesCount", String(rows.length)),
    tag(
      "totalDebit",
      total((value) => value > 0n),
    ),
    tag(
      "totalCredit",
      total((value) => value < 0n),
    ),
    ...rows.map(([accountCode, value], index) =>
      wrap("obLine", [
        tag("nr", String(index + 1)),
        tag("accID", identifier(accountCode, "the account")),
        tag("amnt", amount(value)),
        tag("amntTp", side(value)),
      ]),
    ),
  ]);
}

/**
 * The `vat` element of a line. The schema wants the code and the percentage
 * next to the amount, so a line that lacks either has none.
 */
export function xafVatRate(
  line: { readonly taxCode?: string; readonly taxAmount?: bigint },
  rates: ReadonlyMap<string, AuditTaxCode>,
): number | undefined {
  return line.taxCode === undefined || line.taxAmount === undefined
    ? undefined
    : rates.get(line.taxCode)?.rateBps;
}

/** Writes the books as an XAF 4.0 file, in the element order of the schema. */
export function exportXaf4(
  books: AuditBooks,
  createdOn: string,
): Iterable<string> {
  const { header } = books;
  const { country, taxId } = header.company;

  if (country === undefined || taxId === undefined) {
    throw new AuditFileError(
      "AUDIT_FILE_INVALID",
      `XAF ${SPEC_PINS.xaf4} needs the company's country and VAT number; pass company.country and company.taxId`,
    );
  }

  const months = monthsBetween(header.startDate, header.endDate);

  const periodOf = (date: string): string => {
    const month = months.find(([, from, to]) => date >= from && date <= to);

    if (month === undefined) {
      throw new AuditFileError(
        "AUDIT_FILE_INVALID",
        `an entry of ${date} is outside the period ${header.startDate} to ${header.endDate}`,
      );
    }

    return String(month[0]);
  };

  const rates = new Map(books.taxCodes.map((code) => [code.code, code]));
  const startYear = header.startDate.slice(0, 4);
  const endYear = header.endDate.slice(0, 4);
  let lineCount = 0;
  let totalDebit = 0n;
  let totalCredit = 0n;

  for (const entry of books.entries) {
    for (const line of entry.lines) {
      lineCount += 1;
      totalDebit += line.debit;
      totalCredit += line.credit;
    }
  }

  const byJournal = Map.groupBy(books.entries, (entry) => entry.journalCode);

  const journals = books.journals.map((journal) =>
    wrap("journal", [
      tag("jrnID", identifier(journal.code, "the journal")),
      tag("desc", journal.name),
      tag("jrnTp", JOURNAL_CODES[journal.type]),
      ...(byJournal.get(journal.code) ?? []).map((entry) =>
        wrap("transaction", [
          tag("nr", identifier(entry.id, "the entry")),
          tag("desc", entry.description),
          tag("periodNumber", periodOf(entry.date)),
          tag("trDt", entry.date),
          ...entry.lines.map((line, index) => {
            const net = line.debit - line.credit;
            const rate = xafVatRate(line, rates);

            return wrap("trLine", [
              tag("nr", String(index + 1)),
              tag("accID", identifier(line.accountCode, "the account")),
              tag("docRef", cut(entry.reference ?? entry.id, 255)),
              tag("effDate", entry.date),
              tag("desc", line.description),
              tag("amnt", amount(net)),
              tag("amntTp", side(net)),
              tag(
                "custSupID",
                line.partyCode === undefined
                  ? undefined
                  : identifier(line.partyCode, "the customer or supplier"),
              ),
              rate === undefined
                ? ""
                : wrap("vat", [
                    tag(
                      "vatID",
                      identifier(line.taxCode ?? "", "the VAT code"),
                    ),
                    tag("vatPerc", percentage(rate)),
                    tag("vatAmnt", amount(line.taxAmount ?? 0n)),
                    tag("vatAmntTp", side(line.taxAmount ?? 0n)),
                  ]),
            ]);
          }),
        ]),
      ),
    ]),
  );

  return [
    `<?xml version="1.0" encoding="UTF-8"?>\n<auditfile xmlns="${XAF_4_NAMESPACE}">`,
    wrap("header", [
      tag(
        "fiscalYear",
        startYear === endYear ? startYear : `${startYear}-${endYear}`,
      ),
      tag("startDate", header.startDate),
      tag("endDate", header.endDate),
      tag("curCode", header.currency),
      tag("dateCreated", createdOn),
      tag("softwareDesc", cut(header.software?.name ?? "better-supabase", 50)),
      tag(
        "softwareVersion",
        cut(header.software?.version ?? SPEC_PINS.xaf4, 20),
      ),
      tag("RGSVersion", header.rgsVersion),
    ]),
    wrap("company", [
      tag("Commercenr", header.company.registrationNumber),
      tag("companyName", cut(header.company.name, 255)),
      tag("taxRegistrationCountry", country),
      tag("taxRegIdent", taxId),
      wrap("customersSuppliers", partiesOf(books)),
      wrap(
        "generalLedger",
        books.accounts.map((account) =>
          wrap("ledgerAccount", [
            tag("accID", identifier(account.code, "the account")),
            tag("accDesc", cut(account.name, 255)),
            tag(
              "accTp",
              account.type === "income" || account.type === "expense"
                ? "P"
                : "B",
            ),
            tag("RGScode", account.rgsCode),
          ]),
        ),
      ),
      wrap(
        "vatCodes",
        books.taxCodes.map((code) =>
          wrap("vatCode", [
            tag("vatID", identifier(code.code, "the VAT code")),
            tag("vatDesc", cut(code.description, 100)),
          ]),
        ),
      ),
      wrap(
        "periods",
        months.map(([number, from, to]) =>
          wrap("period", [
            tag("periodNumber", String(number)),
            tag("startDatePeriod", from),
            tag("endDatePeriod", to),
          ]),
        ),
      ),
      openingOf(books),
      wrap("transactions", [
        tag("linesCount", String(lineCount)),
        tag("totalDebit", amount(totalDebit)),
        tag("totalCredit", amount(totalCredit)),
        ...journals,
      ]),
    ]),
    "</auditfile>\n",
  ];
}
