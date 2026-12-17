import type { StatusChangedEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** Why a grant exists: the plan's allowance, a bought pack or a correction. */
export type CreditGrantKind = "allowance" | "top_up" | "adjustment";

/** A credit grant as its events carry it. Amounts are decimal text. */
export interface CreditGrantEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly kind: CreditGrantKind;
  readonly amount: string;
  /** What is left of the grant after the change. */
  readonly remaining: string;
  /** ISO 8601, or null for a grant that never expires. */
  readonly expiresAt: string | null;
  readonly status: "active" | "exhausted" | "expired" | "revoked";
  readonly reason: string | null;
}

/** A debit of credits as its event carries it. Amounts are decimal text. */
export interface CreditTransactionEventData {
  readonly organizationId: string;
  readonly id: string;
  /** `consume` for usage on a meter, `adjust` for a manual debit. */
  readonly kind: "consume" | "adjust";
  /** The credits taken from grants, as a positive number. */
  readonly amount: string;
  /** What the debit needed beyond the balance, when `enforce` is off. */
  readonly uncovered: string;
  readonly meter: string | null;
  readonly quantity: string | null;
  /** The balance after the debit. */
  readonly balance: string;
}

/** The credit account of a tenant as its events carry it. */
export interface CreditAccountEventData {
  readonly organizationId: string;
  /** The balance now, as decimal text. */
  readonly balance: string;
  /** The low-balance threshold, as decimal text, or null for none. */
  readonly threshold: string | null;
}

/** A rate card line as its events carry it. */
export interface CreditRateEventData {
  readonly meter: string;
  /** Credits per `per` units of the meter, as decimal text. */
  readonly credits: string;
  readonly per: string;
  readonly unit: string | null;
}

/** A plan's credit allowance as its events carry it. */
export interface CreditAllowanceEventData {
  /** Null for an allowance of a plan, set for one tenant's own. */
  readonly organizationId: string | null;
  readonly plan: string;
  readonly amount: string;
  readonly period: "day" | "week" | "month" | "year" | "billing";
}

/** The events of the `credits` block: type to data. */
export type CreditsEvents = {
  readonly "credit_grant.created": CreditGrantEventData;
  readonly "credit_grant.expired": CreditGrantEventData;
  readonly "credit_grant.revoked": CreditGrantEventData;
  readonly "credit_grant.status_changed": StatusChangedEventData;
  readonly "credit_transaction.consumed": CreditTransactionEventData;
  readonly "credit_account.updated": CreditAccountEventData;
  readonly "credit_account.low_balance_reached": CreditAccountEventData;
  readonly "credit_rate.created": CreditRateEventData;
  readonly "credit_rate.updated": CreditRateEventData;
  readonly "credit_rate.deleted": CreditRateEventData;
  readonly "credit_allowance.created": CreditAllowanceEventData;
  readonly "credit_allowance.updated": CreditAllowanceEventData;
  readonly "credit_allowance.deleted": CreditAllowanceEventData;
};

/** The `credits` block's event types, for its manifest and `onBlockEvent`. */
export const creditsEvents: Events<CreditsEvents> = defineEvents({
  "credit_grant.created": event<CreditGrantEventData>(),
  "credit_grant.expired": event<CreditGrantEventData>(),
  "credit_grant.revoked": event<CreditGrantEventData>(),
  "credit_grant.status_changed": event<StatusChangedEventData>(),
  "credit_transaction.consumed": event<CreditTransactionEventData>(),
  "credit_account.updated": event<CreditAccountEventData>(),
  "credit_account.low_balance_reached": event<CreditAccountEventData>(),
  "credit_rate.created": event<CreditRateEventData>(),
  "credit_rate.updated": event<CreditRateEventData>(),
  "credit_rate.deleted": event<CreditRateEventData>(),
  "credit_allowance.created": event<CreditAllowanceEventData>(),
  "credit_allowance.updated": event<CreditAllowanceEventData>(),
  "credit_allowance.deleted": event<CreditAllowanceEventData>(),
});
