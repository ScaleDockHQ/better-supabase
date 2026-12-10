import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { optionalPlainDateOf, plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult } from "../../core/result.ts";
import { amountText, moneyOf } from "../money-codec.ts";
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
import { financingAgreementListSurface } from "./lists.ts";

/**
 * A loan of money; a hire purchase, where the asset is the borrower's once
 * paid; a finance lease, where the lessee may buy it at the residual value; or
 * an operating lease, where it comes back with a usage allowance.
 */
export type FinancingKind =
  | "loan"
  | "hire_purchase"
  | "finance_lease"
  | "operating_lease";

export type FinancingStatus =
  | "draft"
  | "active"
  | "completed"
  | "settled"
  | "terminated";

export interface FinancingOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the agreement's extra columns (columns the app's
   * schema files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Financing<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** The terms a schedule is worked out from. */
export interface FinancingTerms {
  /** Default `loan`. */
  readonly kind?: FinancingKind;
  /** The cash price of the asset, or the loan amount. */
  readonly price: Money;
  readonly downPayment?: Money;
  /** Added to the amount financed, such as an arrangement fee. */
  readonly fees?: Money;
  /** The nominal yearly rate in basis points: 599 is 5.99%. */
  readonly annualRateBps: number;
  readonly termMonths: number;
  /** A loan's last, larger payment, or a lease's residual value. */
  readonly balloon?: Money;
  /** Default: today. */
  readonly startsOn?: Temporal.PlainDate;
  /** Default: a month after the start. */
  readonly firstDueOn?: Temporal.PlainDate;
}

/** One installment of a schedule. */
export interface FinancingInstallment {
  /** Absent on a quote. */
  readonly id?: string;
  readonly sequence: number;
  /** `balloon`: a loan's last, larger payment. */
  readonly kind: "regular" | "balloon";
  readonly dueOn: Temporal.PlainDate;
  readonly amount: Money;
  readonly principal: Money;
  readonly interest: Money;
  /** The principal left once it is paid. */
  readonly balanceAfter: Money;
  /** Absent on a quote. */
  readonly status?: "scheduled" | "posted" | "cancelled";
  readonly transactionId?: string;
  readonly postedAt?: Temporal.Instant;
}

/** A schedule worked out from terms, saved nowhere. */
export interface FinancingQuote {
  readonly kind: FinancingKind;
  /** The amount financed: price less down payment plus fees. */
  readonly principal: Money;
  /** Each monthly installment. */
  readonly payment: Money;
  readonly balloon: Money;
  readonly firstDueOn: Temporal.PlainDate;
  readonly totalInterest: Money;
  /** Down payment, installments and the balloon or residual. */
  readonly totalPayable: Money;
  readonly installments: readonly FinancingInstallment[];
}

/** A loan or lease of an asset to a party. `F` types the extra columns. */
export interface FinancingAgreement<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId?: string;
  readonly party: RecordRef;
  readonly title: string;
  readonly kind: FinancingKind;
  readonly status: FinancingStatus;
  readonly price: Money;
  readonly downPayment: Money;
  readonly fees: Money;
  readonly principal: Money;
  readonly annualRateBps: number;
  readonly termMonths: number;
  readonly balloon: Money;
  readonly payment: Money;
  readonly startsOn: Temporal.PlainDate;
  readonly firstDueOn: Temporal.PlainDate;
  /** A year, for an operating lease. */
  readonly usageAllowance?: number;
  readonly usageUnit?: string;
  readonly excessPrice: Money;
  readonly startMeter?: number;
  readonly endMeter?: number;
  /** The principal not yet due, from the ledger. */
  readonly outstandingPrincipal: Money;
  /** Posted installments and charges less payments, from the ledger. */
  readonly balanceDue: Money;
  readonly nextDue?: {
    readonly dueOn: Temporal.PlainDate;
    readonly amount: Money;
  };
  readonly activatedAt?: Temporal.Instant;
  readonly endedOn?: Temporal.PlainDate;
  readonly endReason?: string;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface FinancingAgreementInput<
  F extends object = Record<never, never>,
> extends FinancingTerms {
  readonly party: RecordRef;
  readonly kind: FinancingKind;
  /** Required except for a loan. */
  readonly assetId?: string;
  /** A year, such as 15 000 km; usage past it is charged at the end. */
  readonly usageAllowance?: number;
  readonly usageUnit?: string;
  /** Per usage unit past the allowance. */
  readonly excessPrice?: Money;
  readonly title?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface FinancingListOptions {
  readonly status?: FinancingStatus | readonly FinancingStatus[];
  readonly kind?: FinancingKind;
  readonly assetId?: string;
  readonly party?: RecordRef;
  readonly pageSize?: number;
}

/** What paying an agreement off on a day takes. */
export interface FinancingPayoff {
  readonly agreementId: string;
  readonly payoffOn: Temporal.PlainDate;
  /** Due and unpaid, installments due by then included. */
  readonly arrears: Money;
  readonly outstandingPrincipal: Money;
  /** Since the last installment due, on a 365-day year. */
  readonly accruedInterest: Money;
  readonly fee: Money;
  readonly total: Money;
}

export interface FinancingPaymentInput {
  readonly amount: Money;
  readonly paidAt?: Temporal.Instant;
  /** The payment's reference; a second call with it returns the first. */
  readonly reference?: string;
}

export interface FinancingPayment {
  readonly transactionId: string;
  readonly agreementId: string;
  readonly amount: Money;
  readonly balanceDue: Money;
}

export interface Financing<F extends object = Record<never, never>> {
  /** Works out the schedule of terms without saving it. Needs `financing.read`. */
  quote(terms: FinancingTerms): AsyncResult<FinancingQuote>;
  /** Creates a draft agreement with its schedule. Needs `financing.manage`. */
  create(input: FinancingAgreementInput<F>): AsyncResult<FinancingAgreement<F>>;
  /** Starts a draft: the amount financed goes on the ledger. */
  activate(input: {
    readonly agreementId: string;
    /** The asset's meter at hand-over, for a usage allowance. */
    readonly startMeter?: number;
  }): AsyncResult<FinancingAgreement<F>>;
  /** Posts every installment due by `through` (default today); returns how many. */
  postDueInstallments(options?: {
    readonly through?: Temporal.PlainDate;
    readonly maxRows?: number;
  }): AsyncResult<number>;
  /** Moves a payment from what is due to cash. */
  recordPayment(input: {
    readonly agreementId: string;
    readonly payment: FinancingPaymentInput;
  }): AsyncResult<FinancingPayment>;
  /** What paying the agreement off on a day takes. */
  payoff(input: {
    readonly agreementId: string;
    readonly on?: Temporal.PlainDate;
    readonly fee?: Money;
  }): AsyncResult<FinancingPayoff>;
  /** Pays the agreement off early: the payoff total becomes due. */
  settle(input: {
    readonly agreementId: string;
    readonly on?: Temporal.PlainDate;
    readonly fee?: Money;
  }): AsyncResult<FinancingAgreement<F>>;
  /**
   * Ends an agreement whose installments have all posted: a lease's residual is
   * bought (`purchase`) or the asset returns, and usage past the allowance is
   * charged.
   */
  complete(input: {
    readonly agreementId: string;
    readonly endMeter?: number;
    readonly purchase?: boolean;
  }): AsyncResult<FinancingAgreement<F>>;
  /** Ends a draft, or an active agreement with the principal called in. */
  terminate(input: {
    readonly agreementId: string;
    readonly reason?: string;
  }): AsyncResult<FinancingAgreement<F>>;
  /** Needs `financing.read`. */
  get(agreementId: string): AsyncResult<FinancingAgreement<F>>;
  /** Latest start first. A capped convenience; `financingAgreementPage` pages. */
  list(
    options?: FinancingListOptions,
  ): AsyncResult<readonly FinancingAgreement<F>[]>;
  /** One keyset page of agreements. */
  financingAgreementPage(
    options?: PageOptions,
  ): AsyncResult<ListPage<FinancingAgreement<F>>>;
  /** The values of each facet of agreements and their counts. */
  financingAgreementFacets(
    options?: FacetOptions,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many agreements match the page's filters. */
  financingAgreementCount(options?: CountOptions): AsyncResult<Count>;
  /** An agreement's schedule, in order. */
  installments(
    agreementId: string,
  ): AsyncResult<readonly FinancingInstallment[]>;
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

function optionalNumber(value: unknown): number | undefined {
  if (value === null || value === undefined || value === "") {
    return undefined;
  }

  const found = Number(value);

  return Number.isFinite(found) ? found : undefined;
}

function optionalInstant(
  value: unknown,
  field: string,
): Temporal.Instant | undefined {
  return value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);
}

function metadataOf(value: unknown): Readonly<Record<string, unknown>> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return {};
  }

  // SAFETY: a non-null, non-array object is a record of its keys.
  return value as Readonly<Record<string, unknown>>;
}

function installmentOf(
  value: unknown,
  currency: unknown,
): FinancingInstallment {
  const row = recordOf(value, "list_financing_installments");

  return {
    sequence: Number(row["sequence"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as "regular" | "balloon",
    dueOn: plainDateOf(row["dueOn"]),
    amount: moneyOf(row["amount"], currency, "amount"),
    principal: moneyOf(row["principal"], currency, "principal"),
    interest: moneyOf(row["interest"], currency, "interest"),
    balanceAfter: moneyOf(row["balanceAfter"], currency, "balanceAfter"),
    ...optional("id", optionalText(row["id"])),
    ...optional(
      "status",
      // SAFETY: the SQL check constraint limits status to these values.
      optionalText(row["status"]) as FinancingInstallment["status"],
    ),
    ...optional("transactionId", optionalText(row["transactionId"])),
    ...optional("postedAt", optionalInstant(row["postedAt"], "postedAt")),
  };
}

function agreementOf(value: unknown, fn: string): FinancingAgreement {
  const row = recordOf(value, fn);
  const currency = row["currency"];
  const amount = (field: string): Money => moneyOf(row[field], currency, field);
  const next = isRecord(row["nextDue"]) ? row["nextDue"] : undefined;

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    party: { type: textOf(row["partyType"]), id: textOf(row["partyId"]) },
    title: textOf(row["title"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as FinancingKind,
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as FinancingStatus,
    price: amount("price"),
    downPayment: amount("downPayment"),
    fees: amount("fees"),
    principal: amount("principal"),
    annualRateBps: Number(row["annualRateBps"]),
    termMonths: Number(row["termMonths"]),
    balloon: amount("balloon"),
    payment: amount("payment"),
    startsOn: plainDateOf(row["startsOn"]),
    firstDueOn: plainDateOf(row["firstDueOn"]),
    excessPrice: amount("excessPrice"),
    outstandingPrincipal: amount("outstandingPrincipal"),
    balanceDue: amount("balanceDue"),
    metadata: metadataOf(row["metadata"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional("usageAllowance", optionalNumber(row["usageAllowance"])),
    ...optional("usageUnit", optionalText(row["usageUnit"])),
    ...optional("startMeter", optionalNumber(row["startMeter"])),
    ...optional("endMeter", optionalNumber(row["endMeter"])),
    ...optional(
      "nextDue",
      next === undefined
        ? undefined
        : {
            dueOn: plainDateOf(next["dueOn"]),
            amount: moneyOf(next["amount"], currency, "nextDue"),
          },
    ),
    ...optional(
      "activatedAt",
      optionalInstant(row["activatedAt"], "activatedAt"),
    ),
    ...optional("endedOn", optionalPlainDateOf(row["endedOn"])),
    ...optional("endReason", optionalText(row["endReason"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function termsArg(terms: FinancingTerms): Record<string, unknown> {
  return {
    kind: terms.kind ?? "loan",
    price: amountText(terms.price),
    annualRateBps: terms.annualRateBps,
    termMonths: terms.termMonths,
    ...optional(
      "downPayment",
      terms.downPayment ? amountText(terms.downPayment) : undefined,
    ),
    ...optional("fees", terms.fees ? amountText(terms.fees) : undefined),
    ...optional(
      "balloon",
      terms.balloon ? amountText(terms.balloon) : undefined,
    ),
    ...optional("startsOn", terms.startsOn?.toString()),
    ...optional("firstDueOn", terms.firstDueOn?.toString()),
  };
}

/** The `invalid_input` error when an amount is not in the price's currency. */
function currencyError(
  price: Money,
  others: readonly (Money | undefined)[],
): AsyncResult<never> | undefined {
  return others.some(
    (value) => value !== undefined && value.currency !== price.currency,
  )
    ? AsyncResult.err(
        dbError("invalid_input", "every amount is in the price's currency", {
          hint: "FINANCING_TERMS_INVALID",
        }),
      )
    : undefined;
}

/** The `financing` SQL module as typed calls. */
export function createFinancing<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: FinancingOptions<S>): Financing<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const agreement =
    (fn: string) =>
    (value: unknown): FinancingAgreement =>
      agreementOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "financing agreement fields",
  );

  const agreements = entityList({
    entity: "financing_agreement",
    surface: financingAgreementListSurface,
    call,
    tenant,
    fn: "list_financing_agreements",
    rowOf: agreementOf,
  });

  const client: Financing<F> = {
    quote: (terms) =>
      currencyError(terms.price, [
        terms.downPayment,
        terms.fees,
        terms.balloon,
      ]) ??
      tenant().andThen((organizationId) =>
        call(
          "quote_financing",
          { tenant: organizationId, terms: termsArg(terms) },
          (value) => {
            const row = recordOf(value, "quote_financing");
            const currency = terms.price.currency;

            return {
              // SAFETY: the SQL function checks kind against these values.
              kind: textOf(row["kind"]) as FinancingKind,
              principal: moneyOf(row["principal"], currency, "principal"),
              payment: moneyOf(row["payment"], currency, "payment"),
              balloon: moneyOf(row["balloon"], currency, "balloon"),
              firstDueOn: plainDateOf(row["firstDueOn"]),
              totalInterest: moneyOf(
                row["totalInterest"],
                currency,
                "totalInterest",
              ),
              totalPayable: moneyOf(
                row["totalPayable"],
                currency,
                "totalPayable",
              ),
              installments: recordsOf(
                row["installments"],
                "quote_financing",
              ).map((item) => installmentOf(item, currency)),
            };
          },
        ),
      ),
    create: (input) =>
      currencyError(input.price, [
        input.downPayment,
        input.fees,
        input.balloon,
        input.excessPrice,
      ]) ??
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "create_financing_agreement",
              {
                tenant: organizationId,
                party_type: input.party.type,
                party_id: input.party.id,
                terms: {
                  ...termsArg(input),
                  currency: input.price.currency,
                  ...optional("assetId", input.assetId),
                  ...optional("usageAllowance", input.usageAllowance),
                  ...optional("usageUnit", input.usageUnit),
                  ...optional(
                    "excessPrice",
                    input.excessPrice
                      ? amountText(input.excessPrice)
                      : undefined,
                  ),
                  ...optional("title", input.title),
                  ...optional("metadata", input.metadata),
                },
                ...(checked === undefined ? {} : { fields: checked }),
              },
              agreement("create_financing_agreement"),
            ).andThen(fields.row),
          ),
        ),
    activate: ({ agreementId, startMeter }) =>
      call(
        "activate_financing_agreement",
        { agreement_id: agreementId, start_meter: startMeter ?? null },
        agreement("activate_financing_agreement"),
      ).andThen(fields.row),
    postDueInstallments: (post = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "post_due_installments",
          {
            tenant: organizationId,
            through: post.through?.toString() ?? null,
            max_rows: post.maxRows ?? null,
          },
          (value) => {
            const count = Number(value);

            if (!Number.isInteger(count)) {
              throw new TypeError(
                "post_due_installments did not return a count",
              );
            }

            return count;
          },
        ),
      ),
    recordPayment: ({ agreementId, payment }) =>
      call(
        "record_financing_payment",
        {
          agreement_id: agreementId,
          amount: amountText(payment.amount),
          paid_at: instantArg(payment.paidAt) ?? null,
          reference: payment.reference ?? null,
        },
        (value) => {
          const row = recordOf(value, "record_financing_payment");

          return {
            transactionId: textOf(row["transactionId"]),
            agreementId: textOf(row["agreementId"]),
            amount: moneyOf(row["amount"], row["currency"], "amount"),
            balanceDue: moneyOf(
              row["balanceDue"],
              row["currency"],
              "balanceDue",
            ),
          };
        },
      ),
    payoff: ({ agreementId, on, fee }) =>
      call(
        "quote_financing_payoff",
        {
          agreement_id: agreementId,
          payoff_on: on?.toString() ?? null,
          fee: fee ? amountText(fee) : "0",
        },
        (value) => {
          const row = recordOf(value, "quote_financing_payoff");
          const currency = row["currency"];

          const amount = (field: string): Money =>
            moneyOf(row[field], currency, field);

          return {
            agreementId: textOf(row["agreementId"]),
            payoffOn: plainDateOf(row["payoffOn"]),
            arrears: amount("arrears"),
            outstandingPrincipal: amount("outstandingPrincipal"),
            accruedInterest: amount("accruedInterest"),
            fee: amount("fee"),
            total: amount("total"),
          };
        },
      ),
    settle: ({ agreementId, on, fee }) =>
      call(
        "settle_financing_agreement",
        {
          agreement_id: agreementId,
          settles_on: on?.toString() ?? null,
          fee: fee ? amountText(fee) : "0",
        },
        agreement("settle_financing_agreement"),
      ).andThen(fields.row),
    complete: ({ agreementId, endMeter, purchase }) =>
      call(
        "complete_financing_agreement",
        {
          agreement_id: agreementId,
          end_meter: endMeter ?? null,
          purchase: purchase ?? false,
        },
        agreement("complete_financing_agreement"),
      ).andThen(fields.row),
    terminate: ({ agreementId, reason }) =>
      call(
        "terminate_financing_agreement",
        { agreement_id: agreementId, reason: reason ?? null },
        agreement("terminate_financing_agreement"),
      ).andThen(fields.row),
    get: (agreementId) =>
      call(
        "get_financing_agreement",
        { agreement_id: agreementId },
        agreement("get_financing_agreement"),
      ).andThen(fields.row),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_financing_agreements",
          {
            tenant: organizationId,
            filters: {
              ...optional("status", list.status),
              ...optional("kind", list.kind),
              ...optional("assetId", list.assetId),
              ...(list.party === undefined
                ? {}
                : { partyType: list.party.type, partyId: list.party.id }),
              ...optional("limit", list.pageSize),
            },
          },
          (value) =>
            recordsOf(value, "list_financing_agreements").map(
              agreement("list_financing_agreements"),
            ),
        ).andThen(fields.rows),
      ),
    financingAgreementPage: (page = {}) =>
      agreements
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    financingAgreementFacets: agreements.facets,
    financingAgreementCount: agreements.count,
    installments: (agreementId) =>
      call(
        "list_financing_installments",
        { agreement_id: agreementId },
        (value) =>
          recordsOf(value, "list_financing_installments").map((row) =>
            installmentOf(row, row["currency"]),
          ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "financing",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
