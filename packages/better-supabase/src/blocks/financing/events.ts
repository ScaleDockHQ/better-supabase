import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A financing agreement as its events carry it. */
export interface FinancingAgreementEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly kind: "loan" | "hire_purchase" | "finance_lease" | "operating_lease";
  readonly assetId: string | null;
  readonly partyType: string;
  readonly partyId: string;
  readonly status: "draft" | "active" | "completed" | "settled" | "terminated";
  /** The amount financed in minor units, as text. */
  readonly principal: string;
  /** Each monthly installment in minor units, as text. */
  readonly payment: string;
  readonly currency: string;
}

/** `financing_agreement.charged`: one installment posted on the ledger. */
export interface FinancingAgreementChargedEventData {
  readonly organizationId: string;
  /** The agreement. */
  readonly id: string;
  readonly installmentId: string;
  readonly sequence: number;
  /** An ISO date. */
  readonly dueOn: string;
  readonly amount: string;
  readonly currency: string;
  readonly transactionId: string;
}

/** `financing_agreement.paid`: a payment posted on the ledger. */
export interface FinancingAgreementPaidEventData {
  readonly organizationId: string;
  /** The agreement. */
  readonly id: string;
  readonly transactionId: string;
  readonly amount: string;
  readonly currency: string;
}

/** The events of the `financing` block: type to data. */
export type FinancingEvents = {
  readonly "financing_agreement.created": FinancingAgreementEventData;
  readonly "financing_agreement.activated": FinancingAgreementEventData;
  readonly "financing_agreement.settled": FinancingAgreementEventData;
  readonly "financing_agreement.completed": FinancingAgreementEventData;
  readonly "financing_agreement.terminated": FinancingAgreementEventData;
  readonly "financing_agreement.charged": FinancingAgreementChargedEventData;
  readonly "financing_agreement.paid": FinancingAgreementPaidEventData;
};

/** The `financing` block's event types, for its manifest and `onBlockEvent`. */
export const financingEvents: Events<FinancingEvents> = defineEvents({
  "financing_agreement.created": event<FinancingAgreementEventData>(),
  "financing_agreement.activated": event<FinancingAgreementEventData>(),
  "financing_agreement.settled": event<FinancingAgreementEventData>(),
  "financing_agreement.completed": event<FinancingAgreementEventData>(),
  "financing_agreement.terminated": event<FinancingAgreementEventData>(),
  "financing_agreement.charged": event<FinancingAgreementChargedEventData>(),
  "financing_agreement.paid": event<FinancingAgreementPaidEventData>(),
});
