import type { Money } from "./money.ts";
import type { MandateScheme, SequenceType } from "./payments.ts";

import { SPEC_PINS } from "../core/spec-pins.ts";
import { money, toDecimal } from "./money.ts";
import {
  bicTag,
  iban,
  identifier,
  required,
  sepaText,
  tag,
} from "./sepa-text.ts";

/** One collection of a SEPA direct debit file. */
export interface SepaDirectDebit {
  /** The SEPA EndToEndId: at most 35 characters, no spaces. */
  readonly endToEndId: string;
  /** What is collected, in euros. */
  readonly amount: Money;
  /** The mandate's unique reference (`MndtId`). */
  readonly mandateReference: string;
  /** The day the debtor signed the mandate. */
  readonly mandateSignedOn: Temporal.PlainDate | string;
  /** `sepa_core` (the default, `CORE`) or `sepa_b2b` (`B2B`). */
  readonly scheme?: MandateScheme;
  /** `FRST`, `RCUR`, `OOFF` or `FNAL`. Defaults to `RCUR`. */
  readonly sequence?: SequenceType;
  readonly debtorName: string;
  readonly debtorIban: string;
  readonly debtorBic?: string;
  /** The unstructured remittance information. */
  readonly remittance?: string;
}

const DATE_TIME =
  /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?$/;

/**
 * `createdAt` as an ISODateTime to the second, with its zone: `Z` for an
 * instant, the offset a text gives. Without the zone the bank reads the time in
 * its own.
 */
function createdText(value: Temporal.Instant | string): string {
  const text = value.toString();
  const match = DATE_TIME.exec(text);

  if (!match) {
    throw new RangeError(
      `createdAt is not an ISO 8601 date and time: "${text}"`,
    );
  }

  return `${match[1] ?? ""}${match[2] ?? ""}`;
}

/** What `sepaDirectDebitXml` writes into one `pain.008.001.08` file. */
export interface SepaDirectDebitFile {
  /** The SEPA MsgId: at most 35 characters, unique per file. */
  readonly messageId: string;
  /** When the file was made, as an instant or an ISO 8601 text. */
  readonly createdAt: Temporal.Instant | string;
  /**
   * The day the bank collects, as `Temporal.PlainDate` or `YYYY-MM-DD`. SEPA
   * wants it at least 1 business day after submission for `RCUR` and `FRST`.
   */
  readonly collectionOn: Temporal.PlainDate | string;
  /** The creditor: the account holder who collects. */
  readonly creditorName: string;
  readonly creditorIban: string;
  readonly creditorBic?: string;
  /** The creditor identifier (`CdtrSchmeId`), such as `DE98ZZZ09999999999`. */
  readonly creditorId: string;
  /** The initiating party's name. Defaults to the creditor. */
  readonly initiatingPartyName?: string;
  readonly debits: readonly SepaDirectDebit[];
}

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_AMOUNT = 99_999_999_999n;

function dateOf(value: Temporal.PlainDate | string, field: string): string {
  const text = value.toString();

  if (!DATE.test(text)) {
    throw new RangeError(`${field} is a date as YYYY-MM-DD: "${text}"`);
  }

  return text;
}

const decimalOf = (total: bigint): string => toDecimal(money(total, "EUR"));

/**
 * A SEPA direct debit file as an ISO 20022 `pain.008.001.08` document, for a
 * creditor whose payment provider doesn't collect SEPA debits itself. Debits
 * group into one payment information block per scheme (`CORE` or `B2B`),
 * sequence type and creditor, each with its own count and control sum; the
 * group header totals them. Charges are shared (`SLEV`), the service level is
 * `SEPA`. Names and remittance are cut to the SEPA character set and length.
 * Throws a `RangeError` for a currency other than EUR, an amount of zero or
 * less, a bad IBAN or BIC, a repeated `endToEndId` or an empty file.
 */
export function sepaDirectDebitXml(file: SepaDirectDebitFile): string {
  if (file.debits.length === 0) {
    throw new RangeError("A SEPA file needs at least one debit");
  }

  const collectionOn = dateOf(file.collectionOn, "collectionOn");
  const messageId = identifier(file.messageId, "messageId");
  const created = createdText(file.createdAt);
  const creditor = required(file.creditorName, 70, "creditorName");
  const creditorId = identifier(file.creditorId, "creditorId");
  const creditorIban = iban(file.creditorIban, "creditorIban");
  const seen = new Set<string>();

  const groups = new Map<
    string,
    {
      scheme: MandateScheme;
      sequence: SequenceType;
      count: number;
      total: bigint;
      xml: string[];
    }
  >();

  let all = 0n;

  for (const debit of file.debits) {
    if (debit.amount.currency !== "EUR") {
      throw new RangeError("SEPA direct debits are in EUR");
    }

    if (debit.amount.amount <= 0n || debit.amount.amount > MAX_AMOUNT) {
      throw new RangeError(
        "A debit's amount is more than zero and below 1,000,000,000",
      );
    }

    const endToEndId = identifier(debit.endToEndId, "endToEndId");

    if (seen.has(endToEndId)) {
      throw new RangeError(`endToEndId repeats in the file: "${endToEndId}"`);
    }

    seen.add(endToEndId);

    const scheme = debit.scheme ?? "sepa_core";
    const sequence = debit.sequence ?? "RCUR";
    const key = `${scheme}/${sequence}`;

    const group = groups.get(key) ?? {
      scheme,
      sequence,
      count: 0,
      total: 0n,
      xml: [],
    };

    const remittance =
      debit.remittance === undefined ? "" : sepaText(debit.remittance, 140);

    group.count += 1;
    group.total += debit.amount.amount;
    all += debit.amount.amount;

    group.xml.push(
      `<DrctDbtTxInf><PmtId>${tag("EndToEndId", endToEndId)}</PmtId><InstdAmt Ccy="EUR">${toDecimal(debit.amount)}</InstdAmt><DrctDbtTx><MndtRltdInf>${tag("MndtId", identifier(debit.mandateReference, "mandateReference"))}${tag("DtOfSgntr", dateOf(debit.mandateSignedOn, "mandateSignedOn"))}</MndtRltdInf></DrctDbtTx><DbtrAgt>${bicTag(debit.debtorBic, "debtorBic")}</DbtrAgt><Dbtr>${tag("Nm", required(debit.debtorName, 70, "debtorName"))}</Dbtr><DbtrAcct><Id>${tag("IBAN", iban(debit.debtorIban, "debtorIban"))}</Id></DbtrAcct>${remittance === "" ? "" : `<RmtInf>${tag("Ustrd", remittance)}</RmtInf>`}</DrctDbtTxInf>`,
    );

    groups.set(key, group);
  }

  const initiating = sepaText(file.initiatingPartyName ?? "", 70) || creditor;
  let index = 0;

  const blocks = [...groups.values()].map((group) => {
    index += 1;
    const id = identifier(`${messageId}-${index}`.slice(-35), "PmtInfId");
    const instrument = group.scheme === "sepa_b2b" ? "B2B" : "CORE";

    return `<PmtInf>${tag("PmtInfId", id)}<PmtMtd>DD</PmtMtd><BtchBookg>true</BtchBookg>${tag("NbOfTxs", String(group.count))}${tag("CtrlSum", decimalOf(group.total))}<PmtTpInf><SvcLvl><Cd>SEPA</Cd></SvcLvl><LclInstrm><Cd>${instrument}</Cd></LclInstrm>${tag("SeqTp", group.sequence)}</PmtTpInf>${tag("ReqdColltnDt", collectionOn)}<Cdtr>${tag("Nm", creditor)}</Cdtr><CdtrAcct><Id>${tag("IBAN", creditorIban)}</Id></CdtrAcct><CdtrAgt>${bicTag(file.creditorBic, "creditorBic")}</CdtrAgt><ChrgBr>SLEV</ChrgBr><CdtrSchmeId><Id><PrvtId><Othr>${tag("Id", creditorId)}<SchmeNm><Prtry>SEPA</Prtry></SchmeNm></Othr></PrvtId></Id></CdtrSchmeId>${group.xml.join("")}</PmtInf>`;
  });

  return `<?xml version="1.0" encoding="UTF-8"?>
<Document xmlns="urn:iso:std:iso:20022:tech:xsd:${SPEC_PINS.pain008v08}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><CstmrDrctDbtInitn><GrpHdr>${tag("MsgId", messageId)}${tag("CreDtTm", created)}${tag("NbOfTxs", String(file.debits.length))}${tag("CtrlSum", decimalOf(all))}<InitgPty>${tag("Nm", initiating)}</InitgPty></GrpHdr>${blocks.join("")}</CstmrDrctDbtInitn></Document>
`;
}
