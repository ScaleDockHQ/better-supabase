import type { Money } from "../../commerce/money.ts";
import type {
  SepaDirectDebit,
  SepaDirectDebitFile,
} from "../../commerce/pain008.ts";
import type { MandateScheme, SequenceType } from "../../commerce/payments.ts";

import { sepaDirectDebitXml } from "../../commerce/pain008.ts";
import { temporal } from "../../core/temporal-required.ts";

/**
 * A SEPA direct debit mandate the creditor keeps itself: the debtor's
 * authorization to collect from their account, with what was collected under it
 * so far.
 */
export interface DirectDebitMandate {
  /** The unique mandate reference (`MndtId`), at most 35 characters. */
  readonly reference: string;
  /** The day the debtor signed the mandate. */
  readonly signedOn: Temporal.PlainDate | string;
  /** `sepa_core` (the default) or `sepa_b2b`. */
  readonly scheme?: MandateScheme | undefined;
  readonly debtorName: string;
  readonly debtorIban: string;
  readonly debtorBic?: string | undefined;
  /** A mandate for one collection only (`OOFF`). */
  readonly oneOff?: boolean | undefined;
  /** Collections made under it so far; 0 makes the next one `FRST`. */
  readonly collections: number;
  /** The day of the last collection. */
  readonly lastCollectedOn?: Temporal.PlainDate | string | undefined;
  /** A final collection (`FNAL`) was made: the mandate is completed. */
  readonly final?: boolean | undefined;
  /** The day the debtor revoked it; no collection on or after this day. */
  readonly revokedOn?: Temporal.PlainDate | string | undefined;
}

/** What `mandateSequence` checks besides the mandate. */
export interface MandateSequenceOptions {
  /** The last collection under the mandate, which completes it (`FNAL`). */
  readonly last?: boolean | undefined;
  /** The collection day, checked against `revokedOn`. Default today. */
  readonly on?: Temporal.PlainDate | string | undefined;
}

/**
 * The SEPA sequence type of the next collection under a mandate: `OOFF` for a
 * one-off mandate, `FRST` for the first collection, `FNAL` for the last and
 * `RCUR` otherwise. Throws a `RangeError` for a mandate revoked on or before
 * the collection day, or one that is completed.
 */
export function mandateSequence(
  mandate: DirectDebitMandate,
  options: MandateSequenceOptions = {},
): SequenceType {
  const { PlainDate, Now } = temporal();

  const on =
    options.on === undefined ? Now.plainDateISO() : PlainDate.from(options.on);

  if (
    mandate.revokedOn !== undefined &&
    PlainDate.compare(PlainDate.from(mandate.revokedOn), on) <= 0
  ) {
    throw new RangeError(`Mandate ${mandate.reference} was revoked`);
  }

  if (mandate.final || (mandate.oneOff && mandate.collections > 0)) {
    throw new RangeError(`Mandate ${mandate.reference} is completed`);
  }

  if (mandate.oneOff) {
    return "OOFF";
  }

  if (mandate.collections === 0) {
    return "FRST";
  }

  return options.last ? "FNAL" : "RCUR";
}

/** The mandate revoked from `on`: collections on or after it are refused. */
export function revokeMandate(
  mandate: DirectDebitMandate,
  on: Temporal.PlainDate | string,
): DirectDebitMandate {
  return { ...mandate, revokedOn: on };
}

/** One collection of a batch. */
export interface DirectDebitCollection {
  readonly mandate: DirectDebitMandate;
  /** The SEPA EndToEndId: at most 35 characters, no spaces. */
  readonly endToEndId: string;
  /** What is collected, in euros. */
  readonly amount: Money;
  readonly remittance?: string | undefined;
  /** The last collection under the mandate (`FNAL`). */
  readonly last?: boolean | undefined;
}

/** What `directDebitBatch` needs: the file's header and the collections. */
export interface DirectDebitBatchInput {
  readonly file: Omit<SepaDirectDebitFile, "debits">;
  readonly collections: readonly DirectDebitCollection[];
}

/** A pain.008 file and the mandates as they stand after it is collected. */
export interface DirectDebitBatch {
  /** The ISO 20022 `pain.008.001.08` document. */
  readonly xml: string;
  readonly debits: readonly SepaDirectDebit[];
  /** Each collection's mandate, counted on: store them once the bank accepts. */
  readonly mandates: readonly DirectDebitMandate[];
}

/**
 * A SEPA direct debit batch for the bank: each collection gets its mandate's
 * sequence type on the collection day, and the batch is written as
 * `pain.008.001.08` by `sepaDirectDebitXml`. Throws a `RangeError` for a
 * mandate named twice, a revoked or completed mandate, and everything
 * `sepaDirectDebitXml` refuses.
 */
export function directDebitBatch(
  input: DirectDebitBatchInput,
): DirectDebitBatch {
  const on = temporal().PlainDate.from(input.file.collectionOn);
  const seen = new Set<string>();
  const debits: SepaDirectDebit[] = [];
  const mandates: DirectDebitMandate[] = [];

  for (const collection of input.collections) {
    const { mandate } = collection;

    if (seen.has(mandate.reference)) {
      throw new RangeError(
        `Mandate ${mandate.reference} is collected twice in one batch`,
      );
    }

    seen.add(mandate.reference);

    const sequence = mandateSequence(mandate, { last: collection.last, on });

    debits.push({
      endToEndId: collection.endToEndId,
      amount: collection.amount,
      mandateReference: mandate.reference,
      mandateSignedOn: mandate.signedOn,
      ...(mandate.scheme === undefined ? {} : { scheme: mandate.scheme }),
      sequence,
      debtorName: mandate.debtorName,
      debtorIban: mandate.debtorIban,
      ...(mandate.debtorBic === undefined
        ? {}
        : { debtorBic: mandate.debtorBic }),
      ...(collection.remittance === undefined
        ? {}
        : { remittance: collection.remittance }),
    });
    mandates.push({
      ...mandate,
      collections: mandate.collections + 1,
      lastCollectedOn: input.file.collectionOn.toString(),
      ...(sequence === "FNAL" ? { final: true } : {}),
    });
  }

  return {
    xml: sepaDirectDebitXml({ ...input.file, debits }),
    debits,
    mandates,
  };
}
