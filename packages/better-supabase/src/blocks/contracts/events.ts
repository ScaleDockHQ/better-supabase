import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** `contract.created` and `contract.updated`. */
export interface ContractEventData {
  readonly organizationId: string;
  readonly contractId: string;
  readonly title: string;
  readonly status: string;
}

/** `contract.status_changed`: the contract moved through its lifecycle. */
export interface ContractStatusChangedEventData {
  readonly organizationId: string;
  readonly contractId: string;
  readonly status: string;
  readonly previousStatus: string;
  /** The same as `previousStatus`. */
  readonly from?: string;
  /** The same as `status`. */
  readonly to?: string;
  /** The name of the move, such as `activate`. */
  readonly transition?: string | null;
}

/** `contract.renewed`: an auto-renewing contract reached its end date. */
export interface ContractRenewedEventData {
  readonly organizationId: string;
  readonly contractId: string;
  /** The new end date, `YYYY-MM-DD`. */
  readonly endsOn: string;
  readonly renewedCount: number;
}

/** `contract_obligation.created` and `contract_obligation.updated`. */
export interface ObligationEventData {
  readonly organizationId: string;
  readonly obligationId: string;
  readonly contractId: string;
  readonly status: string;
}

/** `contract_obligation.status_changed`: marked open, done or waived. */
export interface ObligationStatusChangedEventData extends ObligationEventData {
  readonly from?: string;
  readonly to?: string;
  /** The name of the move, such as `complete`; `null` when it stayed. */
  readonly transition?: string | null;
}

/** `contract_coverage.activated`: a coverage or warranty took effect. */
export interface CoverageActivatedEventData {
  readonly organizationId: string;
  readonly coverageId: string;
  /** Absent on a warranty. */
  readonly contractId?: string;
  readonly source: "contract" | "warranty";
  readonly assetId?: string;
  readonly version: number;
}

/**
 * `contract_coverage.override_applied`: a job line's coverage was waived or
 * added by hand.
 */
export interface CoverageOverriddenEventData {
  readonly organizationId: string;
  /** Absent when no coverage applied. */
  readonly coverageId?: string;
  readonly line: "labour" | "parts" | "travel";
  readonly override: "covered" | "billable";
}

/** The events of the `contracts` block: type to data. */
export type ContractsEvents = {
  readonly "contract.created": ContractEventData;
  readonly "contract.updated": ContractEventData;
  readonly "contract.status_changed": ContractStatusChangedEventData;
  readonly "contract.renewed": ContractRenewedEventData;
  readonly "contract_obligation.created": ObligationEventData;
  readonly "contract_obligation.updated": ObligationEventData;
  readonly "contract_obligation.status_changed": ObligationStatusChangedEventData;
  readonly "contract_coverage.activated": CoverageActivatedEventData;
  readonly "contract_coverage.override_applied": CoverageOverriddenEventData;
};

/** The `contracts` block's event types, for its manifest and `onBlockEvent`. */
export const contractsEvents: Events<ContractsEvents> = defineEvents({
  "contract.created": event<ContractEventData>(),
  "contract.updated": event<ContractEventData>(),
  "contract.status_changed": event<ContractStatusChangedEventData>(),
  "contract.renewed": event<ContractRenewedEventData>(),
  "contract_obligation.created": event<ObligationEventData>(),
  "contract_obligation.updated": event<ObligationEventData>(),
  "contract_obligation.status_changed":
    event<ObligationStatusChangedEventData>(),
  "contract_coverage.activated": event<CoverageActivatedEventData>(),
  "contract_coverage.override_applied": event<CoverageOverriddenEventData>(),
});
