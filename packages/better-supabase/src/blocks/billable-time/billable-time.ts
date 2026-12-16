import type { Money } from "../../commerce/money.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { BillableTimeHours } from "./hours.ts";
import type { ProjectCosts } from "./project-costs.ts";

import { bigintOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { AsyncResult } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  amountText,
  currencyMismatch,
  moneyOf,
  optionalAmountText,
  optionalMoneyOf,
} from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { hoursMethods } from "./hours.ts";
import { rateListSurface } from "./lists.ts";
import { projectCostsOf } from "./project-costs.ts";

/** How `unbilled` and `invoice` turn entries into lines. */
export type BillableTimeGrouping = "subject" | "member" | "entry";

export interface BillableTimeOptions
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<BillableTime>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/**
 * An hourly rate on the rate card. Without `userId` and `subject` it is the
 * organization's rate.
 */
export interface TimeRate {
  readonly id: string;
  readonly organizationId: string;
  readonly userId?: string;
  readonly subject?: RecordRef;
  /** Per hour. */
  readonly rate: Money;
  /** What the hour costs the organization, for project costing. */
  readonly cost?: Money;
  readonly effectiveFrom: Temporal.PlainDate;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface TimeRateInput {
  /** Per hour, in minor units. */
  readonly rate: Money;
  /** What the hour costs the organization, in the rate's currency. */
  readonly cost?: Money;
  /** The member the rate is for. */
  readonly userId?: string;
  /** The record the rate is for, such as a project. */
  readonly subject?: RecordRef;
  /** Default: today. The same key and day replaces the rate. */
  readonly effectiveFrom?: Temporal.PlainDate;
}

export interface TimeRateLookup {
  readonly userId?: string;
  readonly subject?: RecordRef;
  /** Default: today. */
  readonly on?: Temporal.PlainDate;
}

/** Which unbilled entries to bill. Every field narrows the selection. */
export interface BillableTimeScope {
  readonly subject?: RecordRef;
  readonly userId?: string;
  /** Entries that started at or after this. */
  readonly starts?: Temporal.Instant;
  /** Entries that started before this. */
  readonly ends?: Temporal.Instant;
  readonly entryIds?: readonly string[];
  /**
   * Only entries a customer approved (`requestHoursApproval`). Entries sent for
   * approval are held back either way until they are approved.
   */
  readonly requireApproval?: boolean;
}

export interface BillableTimeQuery extends BillableTimeScope {
  /** Default `subject`: one line per record and rate. */
  readonly groupBy?: BillableTimeGrouping;
}

/** One invoice line the unbilled time would become. */
export interface BillableTimeLine {
  readonly description: string;
  /** Hours, to four decimals, as text so no precision is lost. */
  readonly quantity: string;
  /** The hourly rate. */
  readonly unitAmount: Money;
  /** `quantity` times `unitAmount`, rounded to a minor unit. */
  readonly amount: Money;
  readonly entryIds: readonly string[];
  readonly subject?: RecordRef;
  /** Set when lines are grouped by member or entry. */
  readonly userId?: string;
}

/** What `unbilled` returns. */
export interface UnbilledTime {
  readonly lines: readonly BillableTimeLine[];
  /** One total per currency. */
  readonly totals: readonly Money[];
  /** Billable entries no rate covers; `invoice` fails while there are any. */
  readonly unrated: readonly string[];
}

/** What `wipValuation` returns: unbilled time valued on one day. */
export interface WipValuation {
  readonly asOf: Temporal.PlainDate;
  readonly hours: number;
  /** Hours the rate card has no cost for; they are left out of `cost`. */
  readonly uncostedHours: number;
  /** Hours no rate covers; they are left out of `billable`. */
  readonly unratedHours: number;
  /** Per currency: the time at the rate card's cost and at its billing rate. */
  readonly totals: readonly {
    readonly currency: string;
    readonly cost: bigint;
    readonly billable: bigint;
  }[];
}

export interface InvoiceFromTimeInput extends BillableTimeQuery {
  /** Picks the entries billed in this currency; required when they differ. */
  readonly currency?: string;
  /** Default `Time`. */
  readonly title?: string;
  /** The company billed, such as `{ type: "companies", id }`. */
  readonly company?: RecordRef;
  readonly contact?: RecordRef;
  readonly termsDays?: number;
  readonly note?: string;
}

/** The draft invoice `invoice` created. */
export interface TimeInvoice {
  readonly invoiceId: string;
  /** The lines' sum, before discounts and tax. */
  readonly total: Money;
  readonly entryIds: readonly string[];
}

/** The time entries of a posted work order. */
export interface WorkOrderTime {
  readonly workOrderId: string;
  readonly entryIds: readonly string[];
  /** `false` when an earlier call had logged them. */
  readonly created: boolean;
}

export interface InvoiceFromWorkOrderInput extends Omit<
  InvoiceFromTimeInput,
  keyof BillableTimeQuery
> {
  readonly workOrderId: string;
  /** The unit amount of each part on the work order, by part id. */
  readonly partAmounts?: Readonly<Record<string, Money>>;
}

/** The draft invoice `invoiceWorkOrder` created or found. */
export interface WorkOrderInvoice {
  readonly invoiceId: string;
  readonly total: Money;
}

/** A time entry on an invoice, with what it was billed at. */
export interface InvoicedTimeEntry {
  readonly entryId: string;
  readonly invoiceId: string;
  readonly userId: string;
  readonly subject?: RecordRef;
  readonly startedAt: Temporal.Instant;
  readonly seconds: number;
  /** The hourly rate it was billed at. */
  readonly rate: Money;
  readonly createdAt: Temporal.Instant;
}

/** What a charge rule bills; time stays with `invoice`. */
export type ChargeKind = "fixed_fee" | "expense" | "purchase";

/** What makes a rule create a charge. */
export type ChargeTrigger = "completion" | "date" | "percent" | "source";

/** Where a charge is in review. */
export type ChargeStatus = "pending" | "approved" | "invoiced" | "voided";

/** A rule that bills a fixed fee or passes a cost through with a markup. */
export interface ChargeRule {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly kind: ChargeKind;
  readonly trigger: ChargeTrigger;
  /** The record billed. */
  readonly subject?: RecordRef;
  /** The record whose completion or progress fires the rule. */
  readonly ref?: RecordRef;
  readonly dueOn?: Temporal.PlainDate;
  readonly recurrence?: "monthly" | "quarterly" | "yearly";
  /** Basis points complete that fire a `percent` rule: 5000 is 50 percent. */
  readonly thresholdBps?: number;
  /** A fixed fee. */
  readonly amount?: Money;
  /** Basis points added to a passed-through cost. */
  readonly markupBps?: number;
  readonly description?: string;
  readonly active: boolean;
  readonly createdAt: Temporal.Instant;
}

export interface ChargeRuleInput {
  readonly name: string;
  readonly kind: ChargeKind;
  readonly trigger: ChargeTrigger;
  readonly subject?: RecordRef;
  readonly ref?: RecordRef;
  readonly dueOn?: Temporal.PlainDate;
  readonly recurrence?: "monthly" | "quarterly" | "yearly";
  /** Basis points complete that fire a `percent` rule, from 1 to 10000. */
  readonly thresholdBps?: number;
  /** A fixed fee; required for `fixed_fee`. */
  readonly amount?: Money;
  /** Default 0 for `expense` and `purchase`. */
  readonly markupBps?: number;
  readonly description?: string;
  readonly active?: boolean;
}

/** One line of the pending-charge queue. */
export interface BillingCharge {
  readonly id: string;
  readonly organizationId: string;
  readonly ruleId: string;
  readonly kind: ChargeKind;
  readonly triggerKey: string;
  readonly subject?: RecordRef;
  readonly source?: RecordRef;
  /** What the person is billed, markup included. */
  readonly amount: Money;
  /** The cost a pass-through started from. */
  readonly cost?: Money;
  readonly description: string;
  readonly status: ChargeStatus;
  readonly invoiceId?: string;
  readonly createdAt: Temporal.Instant;
}

/** What `fireCharges` matches rules against. */
export type FireChargesInput =
  | { readonly trigger: "completion"; readonly ref: RecordRef }
  | {
      readonly trigger: "percent";
      readonly ref: RecordRef;
      /** How far the record is, in basis points from 1 to 10000. */
      readonly thresholdBps: number;
    }
  | {
      readonly trigger: "date";
      /** Default: today. */
      readonly day?: Temporal.PlainDate;
    }
  | {
      readonly trigger: "source";
      readonly kind: "expense" | "purchase";
      /** The cost record, such as an approved expense. */
      readonly ref: RecordRef;
      /** The record to bill. */
      readonly subject?: RecordRef;
      readonly cost: Money;
      /** The member who logged the cost; they can't approve its charge. */
      readonly userId?: string;
    };

export interface ChargeListQuery {
  readonly status?: ChargeStatus;
  readonly subject?: RecordRef;
  readonly pageSize?: number;
}

export interface InvoiceChargesInput {
  /** Default: the charges' currency, which must be one. */
  readonly currency?: string;
  /** Default `Charges`. */
  readonly title?: string;
  readonly company?: RecordRef;
  readonly contact?: RecordRef;
  readonly termsDays?: number;
  readonly note?: string;
  readonly subject?: RecordRef;
  readonly chargeIds?: readonly string[];
}

/** The draft invoice `invoiceCharges` created. */
export interface ChargeInvoice {
  readonly invoiceId: string;
  readonly total: Money;
  readonly chargeIds: readonly string[];
}

export interface BillableTime extends BillableTimeHours {
  /** Creates a charge rule, or changes `ruleId`. Needs `billable_time.manage`. */
  saveChargeRule(input: {
    readonly ruleId?: string;
    readonly input: Partial<ChargeRuleInput>;
  }): AsyncResult<ChargeRule>;
  /**
   * Deletes a rule that made no charge; turn others off. Needs
   * `billable_time.manage`.
   */
  deleteChargeRule(ruleId: string): AsyncResult<ChargeRule>;
  /** The charge rules, newest first. Needs `billable_time.read`. */
  chargeRules(options?: {
    readonly subject?: RecordRef;
    readonly pageSize?: number;
  }): AsyncResult<readonly ChargeRule[]>;
  /**
   * Creates the pending charges of the rules a trigger matches, one per rule
   * and trigger key, so firing again creates none. A task or project that
   * completes fires its `completion` rules on its own. Needs
   * `billable_time.manage`; a service role call needs no permission.
   */
  fireCharges(input: FireChargesInput): AsyncResult<readonly BillingCharge[]>;
  /** The charge queue, oldest first. Needs `billable_time.read`. */
  charges(query?: ChargeListQuery): AsyncResult<readonly BillingCharge[]>;
  /**
   * Approves pending charges for billing. Needs `billable_time.approve`, and a
   * member can't approve the charge for a cost they logged.
   */
  approveCharges(
    chargeIds: readonly string[],
  ): AsyncResult<readonly BillingCharge[]>;
  /** Voids pending or approved charges. Needs `billable_time.manage`. */
  voidCharges(
    chargeIds: readonly string[],
  ): AsyncResult<readonly BillingCharge[]>;
  /**
   * Bills approved charges on a new draft invoice, one line each. Needs
   * `billable_time.invoice` and `invoices.write`. Fails with `CHARGE_EMPTY`.
   */
  invoiceCharges(input?: InvoiceChargesInput): AsyncResult<ChargeInvoice>;
  /** Sets an hourly rate. Needs `billable_time.manage`. */
  setRate(input: TimeRateInput): AsyncResult<TimeRate>;
  /** Needs `billable_time.manage`. */
  deleteRate(rateId: string): AsyncResult<TimeRate>;
  /**
   * One keyset page of the rate card, newest effective date first. Needs
   * `billable_time.read`. `filters` takes `userId`, `subjectType`, `subjectId`
   * and `currency` as lists; `q` searches the record type and id. The
   * organization comes from `organizationId` or `options.tenant`.
   */
  ratePage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<TimeRate>>;
  /**
   * The values of each facet (`currency`, `subjectType`) and how many rates
   * hold each.
   */
  rateFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many rates match the page's filters. */
  rateCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One rate by id, or a `not_found` error. */
  getRate(rateId: string): AsyncResult<TimeRate>;
  /**
   * The rate that applies to a member's time on a record: member and record
   * first, then the record, the member, the organization. `null` when none
   * does.
   */
  rateFor(lookup?: TimeRateLookup): AsyncResult<TimeRate | null>;
  /** What `invoice` would bill, without billing it. */
  unbilled(query?: BillableTimeQuery): AsyncResult<UnbilledTime>;
  /**
   * The work in progress of unbilled time on a day (today by default): the
   * finished, billable entries no invoice has billed, at cost and at the
   * billing rate. Needs `billable_time.read`.
   */
  wipValuation(asOf?: Temporal.PlainDate): AsyncResult<WipValuation>;
  /**
   * Bills the unbilled time the scope selects on a new draft invoice. Needs
   * `billable_time.invoice` and `invoices.write`. Fails with
   * `TIME_RATE_MISSING`, `BILLABLE_TIME_CURRENCIES` or `BILLABLE_TIME_EMPTY`.
   */
  invoice(input?: InvoiceFromTimeInput): AsyncResult<TimeInvoice>;
  /**
   * Logs the billable journal lines of a posted work order as time entries of
   * the technicians, once. With the dispatch and document-links blocks. Needs
   * `dispatch.read` and the permission to log time for others.
   */
  logWorkOrder(workOrderId: string): AsyncResult<WorkOrderTime>;
  /**
   * Bills a posted work order once: its billable time at the rate card and its
   * parts at `partAmounts`. A second call returns the invoice, until that is
   * voided or deleted. Fails with `BILLABLE_TIME_PART_AMOUNT` for a part
   * without an amount. Needs `billable_time.invoice`, `invoices.write` and
   * `dispatch.read`.
   */
  invoiceWorkOrder(
    input: InvoiceFromWorkOrderInput,
  ): AsyncResult<WorkOrderInvoice>;
  /** The entries an invoice billed. */
  invoicedEntries(
    input: { invoiceId: string } & { readonly pageSize?: number },
  ): AsyncResult<readonly InvoicedTimeEntry[]>;
  /**
   * A tasks project's time at cost, billed time, accounting lines on its
   * `project` dimension, margin and budget use. Needs `billable_time.read`, and
   * the tasks block with projects.
   */
  projectCosts(projectId: string): AsyncResult<ProjectCosts>;
}

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

function subjectOf(row: Record<string, unknown>): RecordRef | undefined {
  const type = optionalText(row["subjectType"]);
  const id = optionalText(row["subjectId"]);

  return type === undefined || id === undefined ? undefined : { type, id };
}

function idsOf(value: unknown, field: string): readonly string[] {
  if (!Array.isArray(value)) {
    throw new TypeError(`${field} is not a list`);
  }

  return value.map((item) => textOf(item));
}

function rateOf(value: unknown, fn: string): TimeRate {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    rate: moneyOf(row["rate"], row["currency"], "time rate"),
    effectiveFrom: temporal().PlainDate.from(textOf(row["effectiveFrom"])),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("userId", optionalText(row["userId"])),
    ...optional("subject", subjectOf(row)),
    ...optional("createdBy", optionalText(row["createdBy"])),
    ...optional("cost", optionalMoneyOf(row["cost"], row["currency"], "cost")),
  };
}

function lineOf(value: unknown): BillableTimeLine {
  const row = recordOf(value, "unbilled_time");

  return {
    description: textOf(row["description"]),
    quantity: String(row["quantity"]),
    unitAmount: moneyOf(row["unitAmount"], row["currency"], "unitAmount"),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    entryIds: idsOf(row["entryIds"], "entryIds"),
    ...optional("subject", subjectOf(row)),
    ...optional("userId", optionalText(row["userId"])),
  };
}

function invoicedOf(value: unknown): InvoicedTimeEntry {
  const row = recordOf(value, "list_invoiced_time");
  const seconds = Number(row["seconds"]);

  if (!Number.isInteger(seconds)) {
    throw new TypeError("seconds is not an integer");
  }

  return {
    entryId: textOf(row["entryId"]),
    invoiceId: textOf(row["invoiceId"]),
    userId: textOf(row["userId"]),
    startedAt: requiredInstant(row["startedAt"], "startedAt"),
    seconds,
    rate: moneyOf(row["rate"], row["currency"], "rate"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("subject", subjectOf(row)),
  };
}

function refOf(
  row: Record<string, unknown>,
  type: string,
  id: string,
): RecordRef | undefined {
  const t = optionalText(row[type]);
  const i = optionalText(row[id]);

  return t === undefined || i === undefined ? undefined : { type: t, id: i };
}

function ruleRowOf(value: unknown, fn: string): ChargeRule {
  const row = recordOf(value, fn);
  const dueOn = optionalText(row["dueOn"]);
  const recurrence = optionalText(row["recurrence"]);
  const currency = optionalText(row["currency"]);
  const amount = optionalText(row["amount"]);
  const markup = row["markupBps"];
  const threshold = row["thresholdBps"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    // SAFETY: the table's check constraints limit these columns to the union.
    kind: textOf(row["kind"]) as ChargeKind,
    // SAFETY: the table's check constraint limits the column to the union.
    trigger: textOf(row["trigger"]) as ChargeTrigger,
    active: row["active"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("subject", refOf(row, "subjectType", "subjectId")),
    ...optional("ref", refOf(row, "refType", "refId")),
    ...optional(
      "dueOn",
      dueOn === undefined ? undefined : temporal().PlainDate.from(dueOn),
    ),
    // SAFETY: the table's check constraint limits the column to the union.
    ...optional("recurrence", recurrence as ChargeRule["recurrence"]),
    ...optional(
      "thresholdBps",
      typeof threshold === "number" ? threshold : undefined,
    ),
    ...optional(
      "amount",
      amount === undefined || currency === undefined
        ? undefined
        : moneyOf(amount, currency, "amount"),
    ),
    ...optional("markupBps", typeof markup === "number" ? markup : undefined),
    ...optional("description", optionalText(row["description"])),
  };
}

function chargeOf(value: unknown, fn: string): BillingCharge {
  const row = recordOf(value, fn);
  const cost = optionalText(row["cost"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ruleId: textOf(row["ruleId"]),
    // SAFETY: the table's check constraint limits the column to the union.
    kind: textOf(row["kind"]) as ChargeKind,
    triggerKey: textOf(row["triggerKey"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    description: textOf(row["description"]),
    // SAFETY: the table's check constraint limits the column to the union.
    status: textOf(row["status"]) as ChargeStatus,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("subject", refOf(row, "subjectType", "subjectId")),
    ...optional("source", refOf(row, "sourceType", "sourceId")),
    ...optional(
      "cost",
      cost === undefined ? undefined : moneyOf(cost, row["currency"], "cost"),
    ),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
  };
}

const chargesOf = (value: unknown, fn: string): readonly BillingCharge[] =>
  recordsOf(value, fn).map((row) => chargeOf(row, fn));

function ruleArg(input: Partial<ChargeRuleInput>): Record<string, unknown> {
  return {
    ...optional("name", input.name),
    ...optional("kind", input.kind),
    ...optional("trigger", input.trigger),
    ...optional("subjectType", input.subject?.type),
    ...optional("subjectId", input.subject?.id),
    ...optional("refType", input.ref?.type),
    ...optional("refId", input.ref?.id),
    ...optional("dueOn", input.dueOn?.toString()),
    ...optional("recurrence", input.recurrence),
    ...optional("thresholdBps", input.thresholdBps),
    ...optional(
      "amount",
      input.amount === undefined ? undefined : amountText(input.amount),
    ),
    ...optional("currency", input.amount?.currency),
    ...optional("markupBps", input.markupBps),
    ...optional("description", input.description),
    ...optional("active", input.active),
  };
}

function fireArg(input: FireChargesInput): Record<string, unknown> {
  switch (input.trigger) {
    case "completion": {
      return {
        trigger: input.trigger,
        refType: input.ref.type,
        refId: input.ref.id,
      };
    }

    case "percent": {
      return {
        trigger: input.trigger,
        refType: input.ref.type,
        refId: input.ref.id,
        thresholdBps: input.thresholdBps,
      };
    }

    case "date": {
      return {
        trigger: input.trigger,
        ...optional("day", input.day?.toString()),
      };
    }

    case "source": {
      return {
        trigger: input.trigger,
        kind: input.kind,
        refType: input.ref.type,
        refId: input.ref.id,
        costAmount: amountText(input.cost),
        costCurrency: input.cost.currency,
        ...optional("subjectType", input.subject?.type),
        ...optional("subjectId", input.subject?.id),
        ...optional("userId", input.userId),
      };
    }

    default: {
      const never: never = input;

      return never;
    }
  }
}

/** A scope as the `jsonb` the SQL reads; absent fields stay absent. */
/** The `create_invoice` attributes of an invoice from time. */
function invoiceAttrs(
  input: Omit<InvoiceFromTimeInput, keyof BillableTimeQuery>,
): Record<string, unknown> {
  return {
    ...optional("currency", input.currency),
    ...optional("title", input.title),
    ...optional("company", input.company),
    ...optional("contact", input.contact),
    ...optional("termsDays", input.termsDays),
    ...optional("note", input.note),
  };
}

function scopeArg(scope: BillableTimeScope): Record<string, unknown> {
  return {
    ...optional("subject", scope.subject),
    ...optional("userId", scope.userId),
    ...optional("starts", instantArg(scope.starts) ?? undefined),
    ...optional("ends", instantArg(scope.ends) ?? undefined),
    ...optional("entryIds", scope.entryIds),
    ...optional("requireApproval", scope.requireApproval),
  };
}

/** A cost in another currency than the rate, as a failed result. */
function rateError(input: TimeRateInput): AsyncResult<never> | undefined {
  const error = currencyMismatch(input.rate.currency, [input.cost]);

  return error === undefined ? undefined : AsyncResult.err(error);
}

/** The `billable-time` SQL module as typed calls. */
export function createBillableTime(options: BillableTimeOptions): BillableTime {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const rateList = entityList<TimeRate, TenantOption>({
    entity: "time rate",
    surface: rateListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_time_rates",
    rowOf: (row, fn) => rateOf(row, fn),
  });

  const client: BillableTime = {
    ...hoursMethods(call, tenant),
    saveChargeRule: ({ ruleId, input }) =>
      tenant().andThen((organizationId) =>
        call(
          "save_charge_rule",
          {
            tenant: organizationId,
            attrs: ruleArg(input),
            rule_id: ruleId ?? null,
          },
          (value) => ruleRowOf(value, "save_charge_rule"),
        ),
      ),
    deleteChargeRule: (ruleId) =>
      call("delete_charge_rule", { rule_id: ruleId }, (value) =>
        ruleRowOf(value, "delete_charge_rule"),
      ),
    chargeRules: (query = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_charge_rules",
          {
            tenant: organizationId,
            subject_type: query.subject?.type ?? null,
            subject_id: query.subject?.id ?? null,
            page_size: query.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_charge_rules").map((row) =>
              ruleRowOf(row, "list_charge_rules"),
            ),
        ),
      ),
    fireCharges: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "fire_charges",
          { tenant: organizationId, attrs: fireArg(input) },
          (value) => chargesOf(value, "fire_charges"),
        ),
      ),
    charges: (query = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_charges",
          {
            tenant: organizationId,
            status: query.status ?? null,
            subject_type: query.subject?.type ?? null,
            subject_id: query.subject?.id ?? null,
            page_size: query.pageSize ?? null,
          },
          (value) => chargesOf(value, "list_charges"),
        ),
      ),
    approveCharges: (chargeIds) =>
      tenant().andThen((organizationId) =>
        call(
          "approve_charges",
          { tenant: organizationId, charge_ids: chargeIds },
          (value) => chargesOf(value, "approve_charges"),
        ),
      ),
    voidCharges: (chargeIds) =>
      tenant().andThen((organizationId) =>
        call(
          "void_charges",
          { tenant: organizationId, charge_ids: chargeIds },
          (value) => chargesOf(value, "void_charges"),
        ),
      ),
    invoiceCharges: (input = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "invoice_charges",
          {
            tenant: organizationId,
            attrs: invoiceAttrs(input),
            scope: {
              ...optional("subject", input.subject),
              ...optional("chargeIds", input.chargeIds),
            },
          },
          (value) => {
            const row = recordOf(value, "invoice_charges");

            return {
              invoiceId: textOf(row["invoiceId"]),
              total: moneyOf(row["total"], row["currency"], "total"),
              chargeIds: idsOf(row["chargeIds"], "chargeIds"),
            };
          },
        ),
      ),
    ratePage: (page = {}) => rateList.page(page),
    rateFacets: (facets = {}) => rateList.facets(facets),
    rateCount: (count = {}) => rateList.count(count),
    getRate: (rateId) =>
      call("get_time_rate", { rate_id: rateId }, (value) =>
        rateOf(value, "get_time_rate"),
      ),
    setRate: (input) =>
      rateError(input) ??
      tenant().andThen((organizationId) =>
        call(
          "set_time_rate",
          {
            tenant: organizationId,
            rate: amountText(input.rate),
            currency: input.rate.currency,
            user_id: input.userId ?? null,
            subject_type: input.subject?.type ?? null,
            subject_id: input.subject?.id ?? null,
            effective_from: input.effectiveFrom?.toString() ?? null,
            cost_amount: optionalAmountText(input.cost),
          },
          (value) => rateOf(value, "set_time_rate"),
        ),
      ),
    deleteRate: (rateId) =>
      call("delete_time_rate", { rate_id: rateId }, (value) =>
        rateOf(value, "delete_time_rate"),
      ),
    rateFor: (lookup = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "time_rate",
          {
            tenant: organizationId,
            user_id: lookup.userId ?? null,
            subject_type: lookup.subject?.type ?? null,
            subject_id: lookup.subject?.id ?? null,
            on_day: lookup.on?.toString() ?? null,
          },
          (value) => (value === null ? null : rateOf(value, "time_rate")),
        ),
      ),
    unbilled: (query = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "unbilled_time",
          {
            tenant: organizationId,
            scope: scopeArg(query),
            group_by: query.groupBy ?? "subject",
          },
          (value) => {
            const row = recordOf(value, "unbilled_time");

            return {
              lines: recordsOf(row["lines"], "unbilled_time").map(lineOf),
              totals: recordsOf(row["totals"], "unbilled_time").map((total) =>
                moneyOf(total["amount"], total["currency"], "total"),
              ),
              unrated: idsOf(row["unrated"], "unrated"),
            };
          },
        ),
      ),
    wipValuation: (asOf) =>
      tenant().andThen((organizationId) =>
        call(
          "wip_valuation",
          { tenant: organizationId, as_of: asOf?.toString() ?? null },
          (value) => {
            const row = recordOf(value, "wip_valuation");

            return {
              asOf: temporal().PlainDate.from(textOf(row["asOf"])),
              hours: Number(row["hours"]),
              uncostedHours: Number(row["uncostedHours"]),
              unratedHours: Number(row["unratedHours"]),
              totals: recordsOf(row["totals"], "wip_valuation").map(
                (total) => ({
                  currency: textOf(total["currency"]),
                  cost: bigintOf(total["cost"], "cost"),
                  billable: bigintOf(total["billable"], "billable"),
                }),
              ),
            };
          },
        ),
      ),
    invoice: (input = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "invoice_from_time",
          {
            tenant: organizationId,
            attrs: {
              ...optional("currency", input.currency),
              ...optional("title", input.title),
              ...optional("company", input.company),
              ...optional("contact", input.contact),
              ...optional("termsDays", input.termsDays),
              ...optional("note", input.note),
            },
            scope: scopeArg(input),
            group_by: input.groupBy ?? "subject",
          },
          (value) => {
            const row = recordOf(value, "invoice_from_time");

            return {
              invoiceId: textOf(row["invoiceId"]),
              total: moneyOf(row["total"], row["currency"], "total"),
              entryIds: idsOf(row["entryIds"], "entryIds"),
            };
          },
        ),
      ),
    logWorkOrder: (workOrderId) =>
      call("time_from_work_order", { work_order_id: workOrderId }, (value) => {
        const row = recordOf(value, "time_from_work_order");

        return {
          workOrderId: textOf(row["workOrderId"]),
          entryIds: idsOf(row["entryIds"], "entryIds"),
          created: row["created"] === true,
        };
      }),
    invoiceWorkOrder: ({ workOrderId, partAmounts = {}, ...input }) =>
      call(
        "invoice_from_work_order",
        {
          work_order_id: workOrderId,
          attrs: {
            ...invoiceAttrs(input),
            partAmounts: Object.fromEntries(
              Object.entries(partAmounts).map(([part, amount]) => [
                part,
                amountText(amount),
              ]),
            ),
          },
        },
        (value) => {
          const row = recordOf(value, "invoice_from_work_order");

          return {
            invoiceId: textOf(row["id"]),
            total: moneyOf(row["total"], row["currency"], "total"),
          };
        },
      ),
    invoicedEntries: ({ invoiceId, ...list }) =>
      call(
        "list_invoiced_time",
        { invoice: invoiceId, page_size: list.pageSize ?? null },
        (value) => recordsOf(value, "list_invoiced_time").map(invoicedOf),
      ),
    projectCosts: (projectId) =>
      call("project_costs", { project_id: projectId }, projectCostsOf),
  };

  return withBlockHooks(client, options.hooks, {
    block: "billable-time",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
