import type { Money } from "../../commerce/money.ts";
import type {
  MandateScheme,
  PaymentReversalReason,
  SequenceType,
} from "../../commerce/payments.ts";
import type { BlockCall } from "../../core/block-helpers.ts";
import type { DbError } from "../../core/errors.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { PayInput, PayOutcome } from "./payments.ts";

import { money } from "../../commerce/money.ts";
import { iban, identifier } from "../../commerce/sepa-text.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** Where a mandate stands. `pending` waits for its first online payment. */
export type PaymentMandateStatus =
  | "pending"
  | "active"
  | "revoked"
  | "completed";

/**
 * A SEPA direct debit mandate the tenant keeps for a payer. Its fields named
 * like `DirectDebitMandate` (`better-supabase/blocks/banking`), so a stored
 * mandate goes straight into `directDebitBatch`.
 */
export interface PaymentMandate {
  readonly id: string;
  readonly organizationId: string;
  /** The customer or other record the mandate belongs to. */
  readonly payer: RecordRef;
  readonly provider?: string;
  /** The unique mandate reference (`MndtId`), at most 35 characters. */
  readonly reference: string;
  readonly scheme: MandateScheme;
  /** The day the debtor signed. */
  readonly signedOn: Temporal.PlainDate;
  readonly debtorName: string;
  readonly debtorIban: string;
  readonly debtorBic?: string;
  readonly oneOff: boolean;
  readonly status: PaymentMandateStatus;
  /** The sequence type of the next collection (`FNAL` is chosen per batch). */
  readonly sequence: SequenceType;
  /** Collections made under it so far. */
  readonly collections: number;
  readonly lastCollectedOn?: Temporal.PlainDate;
  /** A final collection was made. */
  readonly final: boolean;
  /** The online payment that captured the mandate. */
  readonly firstPaymentId?: string;
  readonly activatedAt?: Temporal.Instant;
  /** No collection on or after this day. */
  readonly revokedOn?: Temporal.PlainDate;
  readonly revokedReason?: string;
  /** The retry policy after a reversal. */
  readonly retryAfterDays: number;
  readonly retryMaxAttempts: number;
  /** Retries made since the last regular collection. */
  readonly retryAttempts: number;
  readonly reversedOn?: Temporal.PlainDate;
  /** The day the next retry is due. */
  readonly nextRetryOn?: Temporal.PlainDate;
  /** The retries are spent: ask the payer to pay online. */
  readonly requestDue: boolean;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** The retry policy after a reversal (storno). */
export interface MandateRetryPolicy {
  /** Days after the reversal to collect again. Default 3. */
  readonly afterDays?: number;
  /** How many retries before a payment request. Default 3. */
  readonly maxAttempts?: number;
}

/** The defaults of `MandateRetryPolicy`. */
export const DEFAULT_MANDATE_RETRY: Required<MandateRetryPolicy> = {
  afterDays: 3,
  maxAttempts: 3,
};

export interface SavePaymentMandateInput {
  readonly payer: RecordRef;
  /** The `MndtId`. Default: a generated `MND-` reference. */
  readonly reference?: string;
  /** Default `sepa_core`. */
  readonly scheme?: MandateScheme;
  /** Default today. */
  readonly signedOn?: Temporal.PlainDate | string;
  readonly debtorName: string;
  readonly debtorIban: string;
  readonly debtorBic?: string;
  /** A mandate for one collection only. */
  readonly oneOff?: boolean;
  /** The payment provider that took the first payment. */
  readonly provider?: string;
  /** Skip the first payment: the debtor signed a paper or e-signed mandate. */
  readonly activated?: boolean;
  /** Overrides the `mandateRetry` option for this mandate. */
  readonly retry?: MandateRetryPolicy;
}

export interface CaptureMandateInput extends SavePaymentMandateInput {
  /** The record the small first payment is booked on. */
  readonly payable: RecordRef;
  /**
   * What the debtor pays online to sign: a small amount, such as EUR 0.01 or
   * the first invoice. Default EUR 0.01.
   */
  readonly amount?: Money;
  /**
   * The same key returns the payment made first. Pass a `reference` too, so a
   * retried request finds the same mandate.
   */
  readonly idempotencyKey: string;
  readonly customer?: string;
  readonly description?: string;
  readonly returnUrl?: string;
}

export interface CaptureMandateOutcome {
  readonly mandate: PaymentMandate;
  /** The payment to hand to the payer, with its client secret or redirect. */
  readonly payment: PayOutcome;
}

export interface ReverseMandateInput {
  readonly mandateId: string;
  /** Default today. */
  readonly reversedOn?: Temporal.PlainDate | string;
  /** Why it came back. Only a short balance or an unknown reason is retried. */
  readonly reason?: PaymentReversalReason;
  /**
   * What to open online when the retries are spent, or when the reason can't be
   * retried. Without it nothing is opened and `requestDue` stays set.
   */
  readonly request?: {
    readonly payable: RecordRef;
    readonly amount: Money;
    readonly idempotencyKey?: string;
    readonly returnUrl?: string;
    readonly description?: string;
  };
}

export interface ReverseMandateOutcome {
  readonly mandate: PaymentMandate;
  /** The payment request opened when the retries are spent. */
  readonly request?: PayOutcome;
}

export interface PaymentMandateListOptions {
  readonly payer?: RecordRef;
  readonly status?: PaymentMandateStatus;
  /** Mandates whose retry is due on or before this day. */
  readonly retryDueOn?: Temporal.PlainDate | string;
  /** Only the mandates that wait for a payment request. */
  readonly requestDue?: boolean;
  readonly limit?: number;
}

/** The mandate methods of the `payments` client. */
export interface PaymentMandates {
  /** Saves a mandate. It is pending until its first online payment succeeds. */
  saveMandate(input: SavePaymentMandateInput): AsyncResult<PaymentMandate>;
  /**
   * Captures a mandate through a first small online payment: saves it, opens
   * the payment with the provider and links the two. The mandate turns active
   * when the payment succeeds, which the provider's webhook reports.
   */
  captureMandate(
    input: CaptureMandateInput,
  ): AsyncResult<CaptureMandateOutcome>;
  getMandate(input: {
    readonly mandateId: string;
  }): AsyncResult<PaymentMandate>;
  mandates(
    options?: PaymentMandateListOptions,
  ): AsyncResult<readonly PaymentMandate[]>;
  /** Revokes from a day on (default today): no collection, no retry. */
  revokeMandate(input: {
    readonly mandateId: string;
    readonly on?: Temporal.PlainDate | string;
    readonly reason?: string;
  }): AsyncResult<PaymentMandate>;
  /**
   * Counts a collection once the bank accepted the file, as the `mandates` of
   * `directDebitBatch` say. A one-off or `final` collection completes it.
   */
  recordMandateCollection(input: {
    readonly mandateId: string;
    readonly collectedOn?: Temporal.PlainDate | string;
    readonly final?: boolean;
  }): AsyncResult<PaymentMandate>;
  /**
   * Records a storno. The next collection is due `afterDays` later, up to
   * `maxAttempts` times; then, or when the reason can't be retried, `request`
   * (when given) opens a payment for the payer to pay online.
   */
  reverseMandateCollection(
    input: ReverseMandateInput,
  ): AsyncResult<ReverseMandateOutcome>;
}

const failure = (hint: string, message: string): DbError =>
  dbError("invalid_request", message, { hint });

/** Whether a collection that came back for `reason` is worth collecting again. */
export function reversalRetryable(
  reason: PaymentReversalReason | undefined,
): boolean {
  return (
    reason === undefined ||
    reason === "insufficient_funds" ||
    reason === "other"
  );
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

function optionalDate(value: unknown): Temporal.PlainDate | undefined {
  const text = optionalText(value);

  return text === undefined ? undefined : temporal().PlainDate.from(text);
}

const dateArg = (
  value: Temporal.PlainDate | string | undefined,
): string | null => (value === undefined ? null : value.toString());

const STATUSES: readonly PaymentMandateStatus[] = [
  "pending",
  "active",
  "revoked",
  "completed",
];

const SEQUENCES: readonly SequenceType[] = ["FRST", "RCUR", "OOFF", "FNAL"];

/** A mandate row of the SQL functions. */
function mandateOf(value: unknown, fn: string): PaymentMandate {
  const row = recordOf(value, fn);
  const status = textOf(row["status"]);
  const sequence = textOf(row["sequence"]);
  const signedOn = optionalDate(row["signedOn"]);

  if (signedOn === undefined) {
    throw new TypeError(`${fn} returned a mandate without signedOn`);
  }

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    payer: { type: textOf(row["payerType"]), id: textOf(row["payerId"]) },
    ...optional("provider", optionalText(row["provider"])),
    reference: textOf(row["reference"]),
    scheme: row["scheme"] === "sepa_b2b" ? "sepa_b2b" : "sepa_core",
    signedOn,
    debtorName: textOf(row["debtorName"]),
    debtorIban: textOf(row["debtorIban"]),
    ...optional("debtorBic", optionalText(row["debtorBic"])),
    oneOff: row["oneOff"] === true,
    status: STATUSES.find((known) => known === status) ?? "pending",
    sequence: SEQUENCES.find((known) => known === sequence) ?? "FRST",
    collections: Number(row["collections"]),
    ...optional("lastCollectedOn", optionalDate(row["lastCollectedOn"])),
    final: row["final"] === true,
    ...optional("firstPaymentId", optionalText(row["firstPaymentId"])),
    ...optional(
      "activatedAt",
      row["activatedAt"] === null || row["activatedAt"] === undefined
        ? undefined
        : requiredInstant(row["activatedAt"], "activatedAt"),
    ),
    ...optional("revokedOn", optionalDate(row["revokedOn"])),
    ...optional("revokedReason", optionalText(row["revokedReason"])),
    retryAfterDays: Number(row["retryAfterDays"]),
    retryMaxAttempts: Number(row["retryMaxAttempts"]),
    retryAttempts: Number(row["retryAttempts"]),
    ...optional("reversedOn", optionalDate(row["reversedOn"])),
    ...optional("nextRetryOn", optionalDate(row["nextRetryOn"])),
    requestDue: row["requestDue"] === true,
    ...optional("createdBy", optionalText(row["createdBy"])),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

/** What the mandate methods take from the payments client. */
export interface MandateDeps {
  readonly call: BlockCall;
  readonly tenant: () => AsyncResult<string>;
  readonly retry: MandateRetryPolicy | undefined;
  readonly pay: (input: PayInput) => AsyncResult<PayOutcome>;
}

/** Checks what the SQL checks too, so a bad mandate fails before a round trip. */
function checked(input: SavePaymentMandateInput): DbError | undefined {
  try {
    iban(input.debtorIban.replaceAll(/\s/g, "").toUpperCase(), "debtorIban");

    if (input.reference !== undefined) {
      identifier(input.reference, "reference");
    }
  } catch (error) {
    return failure(
      "PAYMENT_MANDATE_INVALID",
      error instanceof Error ? error.message : "invalid mandate",
    );
  }

  return undefined;
}

/** The mandate methods, over the payments SQL functions. */
export function mandateMethods(deps: MandateDeps): PaymentMandates {
  const { call, tenant } = deps;

  const mandate =
    (fn: string) =>
    (value: unknown): PaymentMandate =>
      mandateOf(value, fn);

  const policy = (input: SavePaymentMandateInput): MandateRetryPolicy => ({
    ...DEFAULT_MANDATE_RETRY,
    ...deps.retry,
    ...input.retry,
  });

  const save: PaymentMandates["saveMandate"] = (input) => {
    const invalid = checked(input);

    if (invalid) {
      return AsyncResult.err(invalid);
    }

    const retry = policy(input);

    return tenant().andThen((organizationId) =>
      call(
        "create_payment_mandate",
        {
          tenant: organizationId,
          payer_type: input.payer.type,
          payer_id: input.payer.id,
          mandate: {
            ...optional("reference", input.reference),
            ...optional("scheme", input.scheme),
            ...optional("signedOn", dateArg(input.signedOn) ?? undefined),
            debtorName: input.debtorName,
            debtorIban: input.debtorIban,
            ...optional("debtorBic", input.debtorBic),
            ...optional("oneOff", input.oneOff),
            ...optional("provider", input.provider),
            ...optional("activated", input.activated),
            retryAfterDays: retry.afterDays,
            retryMaxAttempts: retry.maxAttempts,
          },
        },
        mandate("create_payment_mandate"),
      ),
    );
  };

  const get = ({
    mandateId,
  }: {
    readonly mandateId: string;
  }): AsyncResult<PaymentMandate> =>
    call(
      "get_payment_mandate",
      { mandate_id: mandateId },
      mandate("get_payment_mandate"),
    );

  return {
    saveMandate: save,
    captureMandate: (input) =>
      save({ ...input, activated: false }).andThen((saved) =>
        deps
          .pay({
            payable: input.payable,
            amount: input.amount ?? money(1n, "EUR"),
            idempotencyKey: input.idempotencyKey,
            ...optional("customer", input.customer),
            ...optional("description", input.description),
            ...optional("returnUrl", input.returnUrl),
            metadata: { mandateReference: saved.reference },
          })
          .andThen((outcome) =>
            call(
              "link_payment_mandate",
              { mandate_id: saved.id, payment_id: outcome.payment.id },
              mandate("link_payment_mandate"),
            ).map((linked) => ({ mandate: linked, payment: outcome })),
          ),
      ),
    getMandate: get,
    mandates: (options = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_payment_mandates",
          {
            tenant: organizationId,
            filters: {
              ...optional("payerType", options.payer?.type),
              ...optional("payerId", options.payer?.id),
              ...optional("status", options.status),
              ...optional(
                "retryDueOn",
                dateArg(options.retryDueOn) ?? undefined,
              ),
              ...optional("requestDue", options.requestDue),
              ...optional("limit", options.limit),
            },
          },
          (value) =>
            recordsOf(value, "list_payment_mandates").map(
              mandate("list_payment_mandates"),
            ),
        ),
      ),
    revokeMandate: ({ mandateId, on, reason }) =>
      call(
        "revoke_payment_mandate",
        {
          mandate_id: mandateId,
          revoked_on: dateArg(on),
          reason: reason ?? null,
        },
        mandate("revoke_payment_mandate"),
      ),
    recordMandateCollection: ({ mandateId, collectedOn, final }) =>
      call(
        "record_payment_mandate_collection",
        {
          mandate_id: mandateId,
          collected_on: dateArg(collectedOn),
          final: final ?? false,
        },
        mandate("record_payment_mandate_collection"),
      ),
    reverseMandateCollection: (input) =>
      call(
        "reverse_payment_mandate_collection",
        {
          mandate_id: input.mandateId,
          reversed_on: dateArg(input.reversedOn),
          retryable: reversalRetryable(input.reason),
        },
        mandate("reverse_payment_mandate_collection"),
      ).andThen((reversed) =>
        AsyncResult.from(async () => {
          const { request } = input;

          if (!reversed.requestDue || request === undefined) {
            return ok<ReverseMandateOutcome>({ mandate: reversed });
          }

          const opened = await deps.pay({
            payable: request.payable,
            amount: request.amount,
            idempotencyKey:
              request.idempotencyKey ??
              `mandate-request:${reversed.id}:${reversed.reversedOn?.toString() ?? ""}`,
            ...optional("returnUrl", request.returnUrl),
            ...optional("description", request.description),
            metadata: { mandateReference: reversed.reference },
          });

          return opened.ok
            ? ok<ReverseMandateOutcome>({
                mandate: reversed,
                request: opened.data,
              })
            : err(opened.error);
        }),
      ),
  };
}
