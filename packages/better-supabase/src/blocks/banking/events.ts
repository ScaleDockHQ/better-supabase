import type { StatusChangedEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** `bank_statement.imported`: a statement or a feed's transactions arrived. */
export interface BankStatementImportedEventData {
  readonly organizationId: string;
  /** The statement. */
  readonly id: string;
  /** The bank account. */
  readonly accountId: string;
  readonly reference: string | null;
  /** How many transactions the import added; replays add none. */
  readonly imported: number;
}

/** What every `bank_transaction.*` event carries. */
export interface BankTransactionEventData {
  readonly organizationId: string;
  /** The bank transaction. */
  readonly id: string;
  /** The bank account. */
  readonly accountId: string;
  /** Minor units of currency as decimal text, negative for money out. */
  readonly amount: string;
  readonly currency: string;
  /** Its status after the change. */
  readonly status: string;
}

/** `bank_transaction.matched`. */
export interface BankTransactionMatchedEventData extends BankTransactionEventData {
  /** What it was matched to. */
  readonly matches: readonly {
    readonly targetType: string;
    readonly targetId: string;
    /** Minor units as decimal text. */
    readonly amount: string;
  }[];
  /** The bank rule that matched it, or null for a manual match. */
  readonly ruleId: string | null;
}

/**
 * `bank_connection.renewal_requested`: a bank connection's consent ends soon
 * (or has ended), so the account holder has to consent again.
 */
export interface BankConnectionRenewalDueEventData {
  readonly organizationId: string;
  /** The bank connection. */
  readonly id: string;
  /** The bank account. */
  readonly accountId: string;
  /** The feed provider, such as `ponto`. */
  readonly provider: string;
  /** When the consent ends, an ISO 8601 timestamp. */
  readonly consentExpiresAt: string;
  /** `true` when the consent has already ended. */
  readonly expired: boolean;
}

/** What every `payment_batch.*` event carries. */
export interface PaymentBatchEventData {
  readonly organizationId: string;
  /** The payment batch. */
  readonly id: string;
  /** The bank account it pays from. */
  readonly accountId: string;
  /** Minor units of currency as decimal text. */
  readonly total: string;
  readonly currency: string;
  readonly itemCount: number;
  /** Its status after the change. */
  readonly status: string;
}

/** The events of the `banking` block: type to data. */
export type BankingEvents = {
  readonly "bank_statement.imported": BankStatementImportedEventData;
  readonly "bank_transaction.matched": BankTransactionMatchedEventData;
  readonly "bank_transaction.unmatched": BankTransactionEventData;
  readonly "bank_connection.renewal_requested": BankConnectionRenewalDueEventData;
  readonly "payment_batch.created": PaymentBatchEventData;
  readonly "payment_batch.posted": PaymentBatchEventData;
  readonly "payment_batch.cancelled": PaymentBatchEventData;
  readonly "payment_batch.status_changed": StatusChangedEventData;
  readonly "payment_batch_item.status_changed": StatusChangedEventData;
  readonly "bank_transaction.status_changed": StatusChangedEventData;
};

/** The `banking` block's event types, for its manifest and `onBlockEvent`. */
export const bankingEvents: Events<BankingEvents> = defineEvents({
  "bank_statement.imported": event<BankStatementImportedEventData>(),
  "bank_transaction.matched": event<BankTransactionMatchedEventData>(),
  "bank_transaction.unmatched": event<BankTransactionEventData>(),
  "bank_connection.renewal_requested":
    event<BankConnectionRenewalDueEventData>(),
  "payment_batch.created": event<PaymentBatchEventData>(),
  "payment_batch.posted": event<PaymentBatchEventData>(),
  "payment_batch.cancelled": event<PaymentBatchEventData>(),
  "payment_batch.status_changed": event<StatusChangedEventData>(),
  "payment_batch_item.status_changed": event<StatusChangedEventData>(),
  "bank_transaction.status_changed": event<StatusChangedEventData>(),
});
