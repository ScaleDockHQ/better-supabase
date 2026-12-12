import type { Money } from "../../commerce/money.ts";
import type { ExtraFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";

/**
 * What a wallet holds: store credit or a gift card (money in a currency), or a
 * prepaid pack (units such as lessons or hours, or money).
 */
export type ValueWalletKind = "credit" | "pack" | "gift_card";

export type ValueWalletStatus = "active" | "closed";

export type ValueLotStatus = "active" | "exhausted" | "expired";

/** Why a lot exists: a sale, a free grant, a correction or an import. */
export type ValueLotSource = "purchase" | "grant" | "adjustment" | "migration";

export type ValueMovementKind =
  | "issue"
  | "consume"
  | "expire"
  | "refund"
  | "restore";

/** A customer's balance in one currency or unit, or one gift card. */
export interface ValueWallet<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  /** The owner. Absent on a gift card that nobody owns yet. */
  readonly party?: RecordRef;
  readonly kind: ValueWalletKind;
  /** A currency such as `EUR`, or for a pack a unit key such as `lesson`. */
  readonly unit: string;
  readonly name: string;
  readonly status: ValueWalletStatus;
  /** The last four characters of a gift card's code. */
  readonly codeHint?: string;
  /** What can be spent now: minor units for money, whole units otherwise. */
  readonly balance: bigint;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns the app's schema files add, typed by `fields`. */
  readonly fields: F;
}

/** One issue of value, with what was paid for it and when it expires. */
export interface ValueLot {
  readonly id: string;
  readonly walletId: string;
  readonly quantity: bigint;
  readonly remaining: bigint;
  /** What the customer paid, in minor units of `fundingCurrency`. */
  readonly paid: bigint;
  readonly fundingCurrency?: string;
  /** The paid share that went to revenue. */
  readonly released: bigint;
  /** The paid share that went back to the customer. */
  readonly refunded: bigint;
  readonly expiresAt?: Temporal.Instant;
  readonly status: ValueLotStatus;
  readonly source: ValueLotSource;
  readonly reference?: RecordRef;
  readonly note?: string;
  readonly createdAt: Temporal.Instant;
}

/** One line of a wallet's history. */
export interface ValueMovement {
  readonly id: string;
  readonly walletId: string;
  readonly lotId?: string;
  readonly kind: ValueMovementKind;
  readonly quantity: bigint;
  /** The paid share that went to revenue; negative on a restore. */
  readonly revenueAmount: bigint;
  /** The paid share that went back to the customer. */
  readonly refundAmount: bigint;
  readonly currency?: string;
  /** The wallet's spendable balance after this movement. */
  readonly balanceAfter: bigint;
  readonly reference?: RecordRef;
  /** The movement a restore undoes. */
  readonly restores?: string;
  readonly note?: string;
  readonly actorId?: string;
  readonly createdAt: Temporal.Instant;
}

/** The wallet an operation addresses. */
export type ValueWalletTarget =
  | { readonly walletId: string }
  | {
      readonly party: RecordRef;
      readonly kind: "credit" | "pack";
      readonly unit: string;
    };

/** What `issue` takes. */
export type ValueIssueInput = (
  | ValueWalletTarget
  | {
      /** A new gift card; its code comes back once. */
      readonly kind: "gift_card";
      readonly unit: string;
    }
) & {
  /** Minor units for money, whole units for a pack. Above zero. */
  readonly quantity: bigint;
  readonly expiresAt?: Temporal.Instant;
  /**
   * What the customer paid for it. It is booked as deferred revenue and
   * released as the value is used or expires. Leave it out for a free grant.
   */
  readonly paid?: Money;
  /** Default `purchase` with `paid`, `grant` without it. */
  readonly source?: ValueLotSource;
  readonly reference?: RecordRef;
  /** A repeat with the same key returns the first result. */
  readonly requestKey?: string;
  readonly note?: string;
  /** The wallet's name, when this opens it. */
  readonly name?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
};

/** `issue`, with the wallet's extra columns. */
export type ValueIssueRequest<F extends object> = ValueIssueInput & {
  readonly fields?: ExtraFields<F>;
};

export interface ValueIssueResult<F extends object = Record<never, never>> {
  readonly wallet: ValueWallet<F>;
  readonly lot: ValueLot;
  readonly movement: ValueMovement;
  /** A new gift card's code. It is never shown again. */
  readonly code?: string;
}

/** What `consume` takes. */
export type ValueConsumeInput = (
  | ValueWalletTarget
  | { readonly code: string }
) & {
  readonly quantity: bigint;
  /** What it pays for, such as a booking or an invoice. */
  readonly reference?: RecordRef;
  readonly requestKey?: string;
  readonly note?: string;
};

/** What `refund` takes. */
export interface ValueRefundInput {
  readonly walletId: string;
  /** One lot; without it every lot that was paid for. */
  readonly lotId?: string;
  /** Default all that remains. */
  readonly quantity?: bigint;
  readonly requestKey?: string;
  readonly note?: string;
}

/** What `consume` and `refund` return: one movement per lot they touched. */
export interface ValueMovementsResult<F extends object = Record<never, never>> {
  readonly wallet: ValueWallet<F>;
  readonly movements: readonly ValueMovement[];
}

export interface ValueExpiredLot {
  readonly lotId: string;
  readonly walletId: string;
  readonly movementId: string;
  readonly quantity: bigint;
}

export interface ValueBalance {
  readonly walletId: string;
  readonly kind: ValueWalletKind;
  readonly unit: string;
  readonly balance: bigint;
  readonly nextExpiry?: Temporal.Instant;
}

/** The deferred revenue stored value accounts for, per currency. */
export interface ValueLiabilityCurrency {
  readonly currency: string;
  readonly paid: Money;
  readonly released: Money;
  readonly refunded: Money;
  readonly outstanding: Money;
}

export interface ValueLiability {
  readonly currencies: readonly ValueLiabilityCurrency[];
  /** What is still unspent, per unit, that an expiry would release. */
  readonly units: readonly {
    readonly unit: string;
    readonly outstanding: bigint;
  }[];
}

/** What `list` filters by. */
export interface ValueWalletListOptions {
  readonly party?: RecordRef;
  readonly kind?: ValueWalletKind;
  readonly unit?: string;
  readonly status?: ValueWalletStatus;
  readonly search?: string;
  readonly pageSize?: number;
}

export interface StoredValueOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the wallet's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<StoredValue<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/** The `stored-value` SQL module as typed calls. */
export interface StoredValue<F extends object = Record<never, never>> {
  /**
   * Issues value into a wallet, opening the wallet when it does not exist.
   * Needs `stored_value.manage`.
   */
  issue(input: ValueIssueRequest<F>): AsyncResult<ValueIssueResult<F>>;
  /**
   * Spends value, lots with the earliest expiry first. Fails with
   * `STORED_VALUE_INSUFFICIENT` when the balance is short and spends nothing
   * then. A repeat with the same `requestKey` returns the first result. Needs
   * `stored_value.redeem`.
   */
  consume(input: ValueConsumeInput): AsyncResult<ValueMovementsResult<F>>;
  /** Pays back unused value that was paid for. Needs `stored_value.manage`. */
  refund(input: ValueRefundInput): AsyncResult<ValueMovementsResult<F>>;
  /** Gives back what a consume movement took. Needs `stored_value.manage`. */
  restore(input: {
    readonly movementId: string;
    readonly note?: string;
  }): AsyncResult<ValueMovementsResult<F>>;
  /**
   * Expires every lot whose expiry has passed. Run it from a cron job. Needs
   * `stored_value.manage`.
   */
  expire(options?: {
    readonly asOf?: Temporal.Instant;
  }): AsyncResult<readonly ValueExpiredLot[]>;
  /** Closes a wallet: what is left is released and nothing more is spent. */
  close(input: {
    readonly walletId: string;
    readonly note?: string;
  }): AsyncResult<ValueWallet<F>>;
  get(walletId: string): AsyncResult<ValueWallet<F>>;
  /** A gift card by its code, or `null` for an unknown code. */
  findGiftCard(code: string): AsyncResult<ValueWallet<F> | null>;
  list(
    options?: ValueWalletListOptions,
  ): AsyncResult<readonly ValueWallet<F>[]>;
  walletPage(options?: PageOptions): AsyncResult<ListPage<ValueWallet<F>>>;
  walletFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  walletCount(options?: CountOptions): AsyncResult<Count>;
  lots(walletId: string): AsyncResult<readonly ValueLot[]>;
  movements(input: {
    readonly walletId: string;
    readonly limit?: number;
  }): AsyncResult<readonly ValueMovement[]>;
  /** What a customer holds, one row per open wallet. */
  balances(party: RecordRef): AsyncResult<readonly ValueBalance[]>;
  /** The deferred revenue stored value stands for. */
  liability(): AsyncResult<ValueLiability>;
}
