import type { Money } from "../../commerce/money.ts";
import type { SepaCreditTransfer } from "./sepa.ts";

import { money } from "../../commerce/money.ts";

/** Where the reserved share of a receipt goes. */
export type VatSavingsTarget =
  /** Held on a ledger account until it is paid to the tax office. */
  | { readonly kind: "hold"; readonly ledgerAccountId: string }
  /** Marked for a transfer to the tenant's own savings account. */
  | {
      readonly kind: "transfer";
      readonly savingsIban: string;
      /** Default `VAT savings`. */
      readonly savingsName?: string;
      readonly savingsBic?: string;
    };

export interface VatSavingsPolicy {
  /**
   * The share of each receipt to set aside, in percent with up to two decimals:
   * `21` sets aside 21%, `17.36` about the VAT in a gross amount at 21%.
   * Between 0 (exclusive) and 100.
   */
  readonly percentage: number;
  readonly target: VatSavingsTarget;
  /** Only receipts in this currency count. Default `EUR`. */
  readonly currency?: string;
}

/** The part of a bank transaction the pot reads. */
export interface VatSavingsReceipt {
  readonly id: string;
  /** Positive money came in; anything else is not a receipt. */
  readonly amount: Money;
}

/** What to set aside for one receipt. */
export interface VatSavingsEntry {
  readonly transactionId: string;
  /** The share, rounded half up to the cent. */
  readonly amount: Money;
  /**
   * The same key for the same receipt: use it as the ledger hold's
   * `reference_id` or the transfer's remittance, so a rerun adds nothing.
   */
  readonly key: string;
  readonly action:
    | {
        readonly kind: "hold";
        readonly ledgerAccountId: string;
        readonly amount: bigint;
        /** `bank_transaction`, for `place_ledger_hold`'s `reference_type`. */
        readonly referenceType: "bank_transaction";
        readonly referenceId: string;
      }
    | { readonly kind: "transfer"; readonly transfer: SepaCreditTransfer };
}

export interface VatSavingsPlan {
  readonly entries: readonly VatSavingsEntry[];
  /** What the entries add up to. */
  readonly total: Money;
  /** The transfers as one SEPA batch when the target is a transfer. */
  readonly transfers: readonly SepaCreditTransfer[];
}

/** `percentage` in basis points, refusing what is not a share of a receipt. */
function basisPoints(percentage: number): bigint {
  const bps = Math.round(percentage * 100);

  if (!Number.isFinite(percentage) || bps <= 0 || bps > 10_000) {
    throw new RangeError(
      `A VAT savings percentage is more than 0 and at most 100, not ${percentage}`,
    );
  }

  return BigInt(bps);
}

/** The share of `amount` that `percentage` sets aside, rounded half up. */
export function vatSavingsAmount(amount: Money, percentage: number): Money {
  const share = (amount.amount * basisPoints(percentage) + 5000n) / 10_000n;

  return money(share, amount.currency);
}

/**
 * The VAT savings pot: a fixed percentage of the receipts, set aside as a hold
 * on a ledger account or marked for a transfer to a savings account. Only money
 * coming in counts, in the policy's currency; a receipt in `alreadyReserved`
 * (by transaction id) is skipped, and one whose share rounds to nothing too.
 * The plan is pure: place the holds with `place_ledger_hold` (the ledger block)
 * or write `transfers` with `sepaCreditTransferXml`.
 */
export function planVatSavings(
  receipts: readonly VatSavingsReceipt[],
  policy: VatSavingsPolicy,
  alreadyReserved: ReadonlySet<string> = new Set(),
): VatSavingsPlan {
  const currency = policy.currency ?? "EUR";
  const entries: VatSavingsEntry[] = [];
  const { target } = policy;

  if (target.kind === "transfer" && currency !== "EUR") {
    throw new RangeError("A SEPA transfer to a savings account is in EUR");
  }

  basisPoints(policy.percentage);

  for (const receipt of receipts) {
    if (
      receipt.amount.currency !== currency ||
      receipt.amount.amount <= 0n ||
      alreadyReserved.has(receipt.id)
    ) {
      continue;
    }

    const share = vatSavingsAmount(receipt.amount, policy.percentage);

    if (share.amount === 0n) {
      continue;
    }

    const key = `vat-savings:${receipt.id}`;

    entries.push({
      transactionId: receipt.id,
      amount: share,
      key,
      action:
        target.kind === "hold"
          ? {
              kind: "hold",
              ledgerAccountId: target.ledgerAccountId,
              amount: share.amount,
              referenceType: "bank_transaction",
              referenceId: receipt.id,
            }
          : {
              kind: "transfer",
              transfer: {
                endToEndId: key.slice(0, 35),
                amount: share,
                creditorName: target.savingsName ?? "VAT savings",
                creditorIban: target.savingsIban,
                ...(target.savingsBic === undefined
                  ? {}
                  : { creditorBic: target.savingsBic }),
                remittance: "VAT savings",
              },
            },
    });
  }

  return {
    entries,
    total: money(
      entries.reduce((sum, entry) => sum + entry.amount.amount, 0n),
      currency,
    ),
    transfers: entries.flatMap((entry) =>
      entry.action.kind === "transfer" ? [entry.action.transfer] : [],
    ),
  };
}
