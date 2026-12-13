import type { Money } from "../../commerce/money.ts";
import type { DunningChannel } from "./dunning-track.ts";

import { addMoney, moneyToJson } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/** The kinds of proof that a reminder reached the debtor. */
export type DeliveryProofKind =
  | "email_log"
  | "read_receipt"
  | "registered_receipt"
  | "postal_tracking"
  | "sms_report"
  | "call_log";

/** The proof kinds a dossier carries. */
export const DELIVERY_PROOF_KINDS: readonly DeliveryProofKind[] = Object.freeze(
  [
    "email_log",
    "read_receipt",
    "registered_receipt",
    "postal_tracking",
    "sms_report",
    "call_log",
  ],
);

/** A reminder that went to the debtor. */
export interface DossierReminder {
  readonly level: number;
  readonly sentOn: Temporal.PlainDate | string;
  readonly channel?: DunningChannel | undefined;
  readonly templateKey?: string | undefined;
  /** The fee the reminder charged, in minor units. */
  readonly fee?: bigint | undefined;
  /** The 14-day letter, which an agency asks for first. */
  readonly notice?: boolean | undefined;
}

/** Proof that one reminder was delivered. */
export interface DossierDeliveryProof {
  readonly kind: DeliveryProofKind;
  /** The provider's message id, the tracking code or the receipt number. */
  readonly reference: string;
  readonly at: Temporal.Instant | string;
  /** The reminder level it proves; a proof without one stands for the invoice. */
  readonly reminderLevel?: number | undefined;
}

/** One invoice in a dossier. */
export interface DossierInvoiceInput {
  readonly id: string;
  readonly number?: string | undefined;
  readonly issuedOn?: Temporal.PlainDate | string | undefined;
  readonly dueOn: Temporal.PlainDate | string;
  readonly total: Money;
  /** What is still open. */
  readonly balance: Money;
  readonly reminders?: readonly DossierReminder[] | undefined;
  readonly proofs?: readonly DossierDeliveryProof[] | undefined;
}

export interface CollectionDossierInput {
  /** The agency or bailiff that collects. */
  readonly agencyPartyId: string;
  readonly debtor: {
    readonly id: string;
    readonly name?: string | undefined;
    readonly consumer?: boolean | undefined;
  };
  readonly invoices: readonly DossierInvoiceInput[];
  /** The day of the handover. */
  readonly handedOverOn: Temporal.PlainDate | string;
  readonly note?: string | undefined;
}

/** A reminder with no proof of delivery. */
export interface DossierGap {
  readonly invoiceId: string;
  readonly level: number;
}

/** The payload that goes to the agency. */
export interface CollectionDossier {
  readonly agencyPartyId: string;
  readonly debtor: CollectionDossierInput["debtor"];
  readonly handedOverOn: Temporal.PlainDate;
  readonly note?: string;
  /** Invoices by due date, then id; reminders by level; proofs by time. */
  readonly invoices: readonly {
    readonly id: string;
    readonly number?: string;
    readonly issuedOn?: Temporal.PlainDate;
    readonly dueOn: Temporal.PlainDate;
    readonly total: Money;
    readonly balance: Money;
    readonly reminders: readonly {
      readonly level: number;
      readonly sentOn: Temporal.PlainDate;
      readonly channel?: DunningChannel;
      readonly templateKey?: string;
      readonly fee: bigint;
      readonly notice: boolean;
      readonly proofs: readonly {
        readonly kind: DeliveryProofKind;
        readonly reference: string;
        readonly at: Temporal.Instant;
      }[];
    }[];
    /** Proofs that name no reminder. */
    readonly proofs: readonly {
      readonly kind: DeliveryProofKind;
      readonly reference: string;
      readonly at: Temporal.Instant;
    }[];
  }[];
  /** What is open, per currency. */
  readonly principal: readonly Money[];
  /**
   * Reminder fees already charged, per currency of the invoices, in minor
   * units.
   */
  readonly reminderFees: ReadonlyMap<string, bigint>;
  /** Reminders an agency cannot rely on: none of their own, no proof. */
  readonly gaps: readonly DossierGap[];
  /**
   * What to do in the handover's own transaction: stop these invoices'
   * reminders, as `handOverToCollection` does.
   */
  readonly stopReminders: {
    readonly invoiceIds: readonly string[];
    readonly agencyPartyId: string;
  };
}

/**
 * Builds the handover dossier for a collection agency or bailiff: the invoices,
 * their reminders and the proofs of delivery as one payload, sorted so the same
 * input always gives the same output. It lists the reminders that have no proof
 * as `gaps`, and names the invoices whose reminders stop with the handover.
 * Throws a `RangeError` for no invoices, a negative balance, a balance above
 * the total, or a currency that differs between an invoice's total and
 * balance.
 */
export function buildCollectionDossier(
  input: CollectionDossierInput,
): CollectionDossier {
  const { Instant, PlainDate } = temporal();

  if (input.invoices.length === 0) {
    throw new RangeError("A dossier has at least one invoice");
  }

  const ids = new Set<string>();

  const invoices = input.invoices.map((invoice) => {
    if (ids.has(invoice.id)) {
      throw new RangeError(`Invoice ${invoice.id} appears twice`);
    }

    ids.add(invoice.id);

    if (
      invoice.total.currency !== invoice.balance.currency ||
      invoice.balance.amount < 0n ||
      invoice.balance.amount > invoice.total.amount
    ) {
      throw new RangeError(
        `Invoice ${invoice.id} has a balance that is not between 0 and its total`,
      );
    }

    const proofs = (invoice.proofs ?? [])
      .map((proof) => ({
        kind: proof.kind,
        reference: proof.reference,
        at: Instant.from(proof.at),
        reminderLevel: proof.reminderLevel,
      }))
      .toSorted((a, b) => Instant.compare(a.at, b.at));

    const reminders = (invoice.reminders ?? [])
      .toSorted((a, b) => a.level - b.level)
      .map((reminder) => ({
        level: reminder.level,
        sentOn: PlainDate.from(reminder.sentOn),
        ...(reminder.channel === undefined
          ? {}
          : { channel: reminder.channel }),
        ...(reminder.templateKey === undefined
          ? {}
          : { templateKey: reminder.templateKey }),
        fee: reminder.fee ?? 0n,
        notice: reminder.notice ?? false,
        proofs: proofs
          .filter((proof) => proof.reminderLevel === reminder.level)
          .map(({ kind, reference, at }) => ({ kind, reference, at })),
      }));

    return {
      id: invoice.id,
      ...(invoice.number === undefined ? {} : { number: invoice.number }),
      ...(invoice.issuedOn === undefined
        ? {}
        : { issuedOn: PlainDate.from(invoice.issuedOn) }),
      dueOn: PlainDate.from(invoice.dueOn),
      total: invoice.total,
      balance: invoice.balance,
      reminders,
      proofs: proofs
        .filter((proof) => proof.reminderLevel === undefined)
        .map(({ kind, reference, at }) => ({ kind, reference, at })),
    };
  });

  invoices.sort(
    (a, b) =>
      PlainDate.compare(a.dueOn, b.dueOn) || a.id.localeCompare(b.id, "en"),
  );

  const principal = new Map<string, Money>();
  const reminderFees = new Map<string, bigint>();
  const gaps: DossierGap[] = [];

  for (const invoice of invoices) {
    const seen = principal.get(invoice.balance.currency);

    principal.set(
      invoice.balance.currency,
      seen ? addMoney(seen, invoice.balance) : invoice.balance,
    );

    for (const reminder of invoice.reminders) {
      reminderFees.set(
        invoice.balance.currency,
        (reminderFees.get(invoice.balance.currency) ?? 0n) + reminder.fee,
      );

      if (reminder.proofs.length === 0 && invoice.proofs.length === 0) {
        gaps.push({ invoiceId: invoice.id, level: reminder.level });
      }
    }
  }

  return {
    agencyPartyId: input.agencyPartyId,
    debtor: input.debtor,
    handedOverOn: PlainDate.from(input.handedOverOn),
    ...(input.note === undefined ? {} : { note: input.note }),
    invoices,
    principal: [...principal.values()],
    reminderFees,
    gaps,
    stopReminders: {
      invoiceIds: invoices.map((invoice) => invoice.id),
      agencyPartyId: input.agencyPartyId,
    },
  };
}

/**
 * The dossier as plain JSON, to hand over as one file: dates are ISO strings,
 * money is `{ amount, currency }` with the amount as a string, and fees are
 * strings keyed by currency.
 */
export function collectionDossierJson(
  dossier: CollectionDossier,
): Record<string, unknown> {
  return {
    agencyPartyId: dossier.agencyPartyId,
    debtor: dossier.debtor,
    handedOverOn: dossier.handedOverOn.toString(),
    ...(dossier.note === undefined ? {} : { note: dossier.note }),
    invoices: dossier.invoices.map((invoice) => ({
      id: invoice.id,
      number: invoice.number,
      issuedOn: invoice.issuedOn?.toString(),
      dueOn: invoice.dueOn.toString(),
      total: moneyToJson(invoice.total),
      balance: moneyToJson(invoice.balance),
      reminders: invoice.reminders.map((reminder) => ({
        ...reminder,
        sentOn: reminder.sentOn.toString(),
        fee: reminder.fee.toString(),
        proofs: reminder.proofs.map((proof) => ({
          ...proof,
          at: proof.at.toString(),
        })),
      })),
      proofs: invoice.proofs.map((proof) => ({
        ...proof,
        at: proof.at.toString(),
      })),
    })),
    principal: dossier.principal.map(moneyToJson),
    reminderFees: Object.fromEntries(
      [...dossier.reminderFees].map(([currency, fee]) => [
        currency,
        fee.toString(),
      ]),
    ),
    gaps: dossier.gaps,
    stopReminders: dossier.stopReminders,
  };
}
