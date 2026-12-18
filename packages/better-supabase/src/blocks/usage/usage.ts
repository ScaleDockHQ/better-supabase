import type { Money } from "../../commerce/money.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { JobHandler } from "../queue/types.ts";
import type { BlockOptions, CursorPageOptions } from "../shared.ts";
import type { StripeSource } from "../stripe.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { tenantOf } from "../../core/tenant-key.ts";
import { amountText } from "../money-codec.ts";
import {
  blockCall,
  eachLimit,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
  applyTemporal,
  pageOf,
  seconds,
} from "../shared.ts";
import { lazyStripe } from "../stripe.ts";

export interface UsageOptions extends BlockOptions {
  /**
   * `withBlockHooks` hooks around the client's methods, such as a check before
   * `consume`.
   */
  readonly hooks?: BlockHooks<Usage>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

export interface RecordUsageOptions {
  /** Default 1. */
  readonly quantity?: number;
  /** A retried call with the same key counts once. */
  readonly idempotencyKey?: string;
  /**
   * What used it, such as `feature:summary` or `api:/v1/search`, kept in the
   * history with `blocks.usage.options.history`.
   */
  readonly source?: string;
  /** More detail for the history entry, such as a document id. */
  readonly metadata?: Readonly<Record<string, unknown>>;
  /**
   * Who used it, for a service transport recording on a user's behalf. Ignored
   * for other callers, whose own user id is recorded.
   */
  readonly actor?: string;
}

/** One meter of a batch. */
export interface UsageEntry {
  readonly meter: string;
  /** Default 1. */
  readonly quantity?: number;
}

export interface UsageBatchRecorded {
  /** False when the idempotency key was seen before for every meter. */
  readonly recorded: boolean;
  /** Today's usage per meter (UTC). */
  readonly today: Readonly<Record<string, number>>;
  /** Usage per meter in its quota's current period, as `current()` reports it. */
  readonly used: Readonly<Record<string, number>>;
}

/** One entry of the usage history. */
export interface UsageHistoryEntry {
  readonly id: number;
  readonly meter: string;
  readonly quantity: number;
  /** The user who used it, or `undefined` for service usage without one. */
  readonly actor: string | undefined;
  readonly source: string | undefined;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly recordedAt: Temporal.Instant;
}

/** Usage of a meter in its current window per actor and source. */
export interface UsageBreakdownEntry {
  readonly actor: string | undefined;
  readonly source: string | undefined;
  readonly quantity: number;
}

export interface UsageHistoryOptions extends CursorPageOptions<number> {
  readonly meter?: string;
  /** Defaults to 100, at most 1000. */
  readonly limit?: number;
  /** Only entries with a lower id, for the next page. */
  readonly cursor?: number;
}

/** What `billPeriod` made of a period. */
export interface UsageBilled {
  /** The draft invoice, or `undefined` when the period had nothing to bill. */
  readonly invoiceId: string | undefined;
  /** False when the period was billed before or had nothing to bill. */
  readonly created: boolean;
  /** How many invoice lines the rating wrote. */
  readonly lines: number;
}

export interface UsageRecorded {
  /** False when the idempotency key was seen before. */
  readonly recorded: boolean;
  /** Today's usage of the meter (UTC). */
  readonly today: number;
  /** Usage in the quota's current period, as `current()` reports it. */
  readonly used: number;
}

export type UsageLeaseStatus = "open" | "settled" | "expired";

export interface UsageLease {
  readonly id: string;
  readonly organizationId: string;
  readonly meter: string;
  readonly idempotencyKey: string;
  readonly capQuantity: number;
  readonly status: UsageLeaseStatus;
  readonly settledQuantity: number | undefined;
  readonly startedAt: Temporal.Instant;
  readonly expiresAt: Temporal.Instant;
  readonly settledAt: Temporal.Instant | undefined;
  /** False when `startLease` replayed an existing lease for the same key. */
  readonly created?: boolean;
}

export interface UsageLeaseSettlement extends UsageLease {
  /** False when the lease had already been settled or expired earlier. */
  readonly settled: boolean;
  readonly recorded?: boolean;
  readonly used?: number;
  readonly today?: number;
}

export interface StartUsageLeaseInput {
  readonly organizationId: string;
  readonly meter: string;
  readonly capQuantity: number;
  readonly expiresAt: Temporal.Instant | string;
  readonly idempotencyKey: string;
  readonly source?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  readonly actor?: string;
}

export interface SettleUsageLeaseInput {
  readonly leaseId: string;
  /**
   * Quantity to record when settling before `expiresAt` (0 through
   * `capQuantity`). Ignored at or after `expiresAt`, which charges
   * `capQuantity`.
   */
  readonly actualQuantity?: number;
}

/**
 * A quota period: a UTC calendar period, or `billing` for the window the app's
 * `usage_billing_period(tenant)` function returns.
 */
export type UsagePeriod = "day" | "week" | "month" | "year" | "billing";

/** One meter of `blocks.usage.options.meters`. */
export interface UsageMeterInfo {
  readonly unit?: string;
  readonly category?: string;
  readonly label?: string;
  /** `counter` when the catalog gives no kind. */
  readonly kind?: "counter" | "distinct" | "computed";
  /** The window a distinct or computed meter measures. */
  readonly period?: UsagePeriod;
}

export interface UsageStatus {
  readonly meter: string;
  /** Usage in the current period. */
  readonly used: number;
  /** `undefined` without a quota and for an unlimited one. */
  readonly limit: number | undefined;
  readonly remaining: number | undefined;
  readonly unlimited: boolean;
  readonly period: UsagePeriod;
  /** When the current period started. */
  readonly startsAt: Temporal.Instant | undefined;
  readonly resetsAt: Temporal.Instant;
  /** From the meter catalog, when the module has one. */
  readonly unit?: string;
  readonly category?: string;
  readonly label?: string;
}

/** A quota that applies to an organization and meter (`usage.quotas`). */
export interface UsageQuota {
  readonly organizationId: string;
  readonly meter: string;
  /** `null` is unlimited. */
  readonly limit: number | null;
  readonly period: UsagePeriod;
}

export interface Usage {
  /** Adds usage without checking the quota (metering only). */
  record(
    input: { organizationId: string; meter: string } & RecordUsageOptions,
  ): AsyncResult<UsageRecorded>;
  /**
   * Counts `subject` once in the current period of a `distinct` meter (active
   * users, say). Repeating a subject changes nothing, and quotas and Stripe
   * reporting read the meter like a counter.
   */
  track(
    input: { organizationId: string; meter: string; subject: string } & {
      readonly period?: UsagePeriod;
    },
  ): AsyncResult<UsageRecorded>;
  /**
   * Recomputes `computed` meters from their query for every tenant it returns,
   * or for one meter. Service role only; returns the rows written. The
   * migration schedules it hourly when pg_cron is installed.
   */
  refresh(meter?: string): AsyncResult<number>;
  /** Adds usage when it fits the quota, or returns `quota_exceeded`. */
  consume(
    input: { organizationId: string; meter: string } & RecordUsageOptions,
  ): AsyncResult<UsageRecorded>;
  /**
   * Adds several meters in one transaction, all or none, such as input and
   * output tokens of one call. The idempotency key covers the batch.
   */
  recordMany(
    input: { organizationId: string; entries: readonly UsageEntry[] } & Omit<
      RecordUsageOptions,
      "quantity"
    >,
  ): AsyncResult<UsageBatchRecorded>;
  /**
   * Like `recordMany`, but checks each meter's quota first; when one doesn't
   * fit, nothing is recorded and the result is `quota_exceeded`.
   */
  consumeMany(
    input: { organizationId: string; entries: readonly UsageEntry[] } & Omit<
      RecordUsageOptions,
      "quantity"
    >,
  ): AsyncResult<UsageBatchRecorded>;
  current(input: {
    organizationId: string;
    meter: string;
  }): AsyncResult<UsageStatus>;
  overview(organizationId: string): AsyncResult<readonly UsageStatus[]>;
  /** Units left in the period, or `undefined` without a quota. */
  remaining(input: {
    organizationId: string;
    meter: string;
  }): AsyncResult<number | undefined>;
  /**
   * Whether `quantity` (default 1) fits the quota right now, without recording
   * anything. A meter without a quota always fits. `consume` stays the call
   * that decides, because the answer can change before the next call.
   */
  canConsume(input: {
    organizationId: string;
    meter: string;
    quantity?: number | undefined;
  }): AsyncResult<boolean>;
  /** The meter catalog (`options.meters`), empty without one. */
  meters(): AsyncResult<Readonly<Record<string, UsageMeterInfo>>>;
  /**
   * The tenant's usage entries, newest first, with who and what used each
   * (`usage.read`). Empty without `blocks.usage.options.history`.
   */
  history(
    input: { organizationId: string } & UsageHistoryOptions,
  ): AsyncResult<readonly UsageHistoryEntry[]>;
  /**
   * The meter's usage in its current quota window per actor and source, largest
   * first (`usage.read`). Empty without the history option.
   */
  breakdown(input: {
    organizationId: string;
    meter: string;
  }): AsyncResult<readonly UsageBreakdownEntry[]>;
  /**
   * Sets the quota of one organization or one plan (give exactly one) on
   * `meter`, for the period's window. `limit: null` is unlimited. An
   * organization's quota overrides its plan's. Needs a service transport.
   */
  setQuota(input: {
    meter: string;
    organizationId?: string | undefined;
    plan?: string | undefined;
    limit: number | null;
    /** Default `month`. */
    period?: UsagePeriod | undefined;
  }): AsyncResult<void>;
  /**
   * The quota of each pair of `organizationIds` and `meters` that has one, in
   * one call: each organization's plans are resolved once. A pair without a
   * quota is left out, and `limit: null` is unlimited. Needs a service
   * transport.
   */
  quotas(input: {
    organizationIds: readonly string[];
    meters: readonly string[];
  }): AsyncResult<readonly UsageQuota[]>;
  /**
   * Removes the quota of one organization or plan on `meter`; resolves to
   * whether there was one. Needs a service transport.
   */
  removeQuota(input: {
    meter: string;
    organizationId?: string | undefined;
    plan?: string | undefined;
  }): AsyncResult<boolean>;
  /**
   * Sets what one unit of `meter` costs in the currency of `unitAmount`, and
   * how many units each period includes (`included`, default 0). Needs a
   * service transport and the `invoices` block with `options.history`.
   */
  setPrice(input: {
    meter: string;
    unitAmount: Money;
    included?: number | undefined;
    label?: string | undefined;
  }): AsyncResult<void>;
  /**
   * Rates the usage history of the UTC days from `periodStart` up to, not
   * including, `periodEnd` by the meter prices into a draft invoice: per meter,
   * the quantity beyond the included units times the unit amount. Billing the
   * same period again returns the first invoice. `invoice` adds invoice fields
   * such as `company` or `termsDays`. Needs a service transport.
   */
  billPeriod(input: {
    organizationId: string;
    periodStart: Temporal.PlainDate;
    periodEnd: Temporal.PlainDate;
    currency?: string | undefined;
    invoice?: Readonly<Record<string, unknown>> | undefined;
  }): AsyncResult<UsageBilled>;
  /**
   * Deletes up to `batch` history entries older than `olderThan` (default 400
   * days, `purge_usage_history`); returns how many.
   */
  purgeHistory(options?: PurgeUsageOptions): AsyncResult<number>;
  /**
   * Deletes up to `batch` idempotency keys of recorded usage older than
   * `olderThan` (default 30 days, `purge_usage_events`); returns how many. A
   * retry with a purged key records again.
   */
  purgeEvents(options?: PurgeUsageOptions): AsyncResult<number>;
  /**
   * A job handler that runs `purgeHistory` and `purgeEvents`; schedule it
   * nightly.
   */
  purgeJob(options?: {
    readonly history?: PurgeUsageOptions;
    readonly events?: PurgeUsageOptions;
  }): JobHandler<unknown>;
  /**
   * Opens a durable metering lease for an additive counter meter without
   * charging or reserving quota (service role). Retrying with the same key
   * returns the original lease without extending `expiresAt`.
   */
  startLease(input: StartUsageLeaseInput): AsyncResult<UsageLease>;
  /**
   * Settles an open usage lease in one transaction (service role). Before
   * `expiresAt` it records `actualQuantity` (0 through `capQuantity`); at or
   * after `expiresAt` it records `capQuantity`. Replays return the stored
   * outcome.
   */
  settleLease(input: SettleUsageLeaseInput): AsyncResult<UsageLeaseSettlement>;
  /**
   * Settles up to `batch` (default 500) expired open leases at their
   * `capQuantity` (service role); returns how many.
   */
  sweepExpiredLeases(options?: {
    readonly batch?: number;
  }): AsyncResult<number>;
}

export interface PurgeUsageOptions {
  /** Seconds, or an interval such as `"90 days"`. */
  readonly olderThan?: number | string;
  /** Defaults to 10000. */
  readonly batch?: number;
}

const numberOf = (value: unknown): number =>
  typeof value === "number" ? value : Number(value);

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : numberOf(value);

const leaseOf = (value: unknown, fn: string): UsageLease => {
  const row = recordOf(value, fn);
  const status = textOf(row["status"]);
  const settledAt = optionalText(row["settled_at"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(tenantOf(row)),
    meter: textOf(row["meter"]),
    idempotencyKey: textOf(row["idempotency_key"]),
    capQuantity: numberOf(row["cap_quantity"]),
    status: status === "settled" || status === "expired" ? status : "open",
    settledQuantity: optionalNumber(row["settled_quantity"]),
    startedAt: toInstant(textOf(row["started_at"])),
    expiresAt: toInstant(textOf(row["expires_at"])),
    settledAt: settledAt ? toInstant(settledAt) : undefined,
    ...(typeof row["created"] === "boolean" ? { created: row["created"] } : {}),
  };
};

const PERIODS: ReadonlySet<string> = new Set([
  "day",
  "week",
  "month",
  "year",
  "billing",
]);

const periodOf = (value: unknown): UsagePeriod => {
  const text = textOf(value);

  // SAFETY: checked against the periods the usage_quotas check allows.
  return PERIODS.has(text) ? (text as UsagePeriod) : "month";
};

function recordedOf(value: unknown): UsageRecorded {
  const row = recordOf(value, "record_usage");

  return {
    recorded: row["recorded"] === true,
    today: numberOf(row["today"]),
    used: numberOf(row["used"]),
  };
}

const perMeter = (value: unknown): Readonly<Record<string, number>> =>
  isRecord(value)
    ? Object.fromEntries(
        Object.entries(value).map(([meter, used]) => [meter, numberOf(used)]),
      )
    : {};

function statusOf(value: unknown): UsageStatus {
  const row = recordOf(value, "usage_status");

  return {
    meter: textOf(row["meter"]),
    used: numberOf(row["used"]),
    limit: optionalNumber(row["limit"]),
    remaining: optionalNumber(row["remaining"]),
    unlimited: row["unlimited"] === true,
    period: periodOf(row["period"]),
    startsAt:
      row["starts_at"] === undefined || row["starts_at"] === null
        ? undefined
        : toInstant(textOf(row["starts_at"])),
    resetsAt: toInstant(textOf(row["resets_at"])),
    ...meterInfo(row),
  };
}

function meterInfo(row: Readonly<Record<string, unknown>>): UsageMeterInfo {
  const unit = optionalText(row["unit"]);
  const category = optionalText(row["category"]);
  const label = optionalText(row["label"]);
  const kind = optionalText(row["kind"]);
  const period = optionalText(row["period"]);

  return {
    ...(unit === undefined ? {} : { unit }),
    ...(category === undefined ? {} : { category }),
    ...(label === undefined ? {} : { label }),
    ...(kind === "counter" || kind === "distinct" || kind === "computed"
      ? { kind }
      : {}),
    ...(period === "day" ||
    period === "week" ||
    period === "month" ||
    period === "year" ||
    period === "billing"
      ? { period }
      : {}),
  };
}

/** Usage metering and quotas over the `usage` module's functions. */
export function createUsage(options: UsageOptions): Usage {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const args = (
    organizationId: string,
    meter: string,
    record: RecordUsageOptions = {},
  ): Record<string, unknown> => ({
    tenant: organizationId,
    meter,
    quantity: record.quantity ?? 1,
    idempotency_key: record.idempotencyKey,
    source: record.source,
    metadata: record.metadata,
    actor: record.actor,
  });

  const batch =
    (check: boolean) =>
    ({
      organizationId,
      entries,
      ...record
    }: { organizationId: string; entries: readonly UsageEntry[] } & Omit<
      RecordUsageOptions,
      "quantity"
    >): AsyncResult<UsageBatchRecorded> =>
      call(
        "record_usage_batch",
        {
          tenant: organizationId,
          entries: JSON.stringify(
            entries.map((entry) => ({
              meter: entry.meter,
              quantity: entry.quantity ?? 1,
            })),
          ),
          idempotency_key: record.idempotencyKey,
          check,
          source: record.source,
          metadata: record.metadata,
          actor: record.actor,
        },
        (value) => {
          const row = recordOf(value, "record_usage_batch");

          return {
            recorded: row["recorded"] === true,
            today: perMeter(row["today"]),
            used: perMeter(row["used"]),
          };
        },
      );

  const current = ({
    organizationId,
    meter,
  }: {
    organizationId: string;
    meter: string;
  }): AsyncResult<UsageStatus> =>
    call("usage_status", { tenant: organizationId, meter }, statusOf);

  const purge =
    (fn: string) =>
    (purgeOptions: PurgeUsageOptions = {}): AsyncResult<number> =>
      call(
        fn,
        {
          older_than:
            purgeOptions.olderThan === undefined
              ? undefined
              : seconds(purgeOptions.olderThan),
          batch: purgeOptions.batch,
        },
        (value) => Number(value ?? 0),
      );

  const purgeHistory = purge("purge_usage_history");
  const purgeEvents = purge("purge_usage_events");

  const client: Usage = {
    setQuota: ({ meter, organizationId, plan, limit, period }) =>
      call(
        "set_usage_quota",
        {
          tenant: organizationId,
          plan,
          meter,
          quota_limit: limit,
          period: period ?? "month",
        },
        () => undefined,
      ),
    quotas: ({ organizationIds, meters }) =>
      call("usage_quotas_for", { tenants: organizationIds, meters }, (value) =>
        (Array.isArray(value) ? value.filter(isRecord) : []).map((row) => ({
          organizationId: textOf(row["tenant"]),
          meter: textOf(row["meter"]),
          limit: optionalNumber(row["quota_limit"]) ?? null,
          period: periodOf(row["period"]),
        })),
      ),
    removeQuota: ({ meter, organizationId, plan }) =>
      call(
        "delete_usage_quota",
        { tenant: organizationId, plan, meter },
        (value) => value === true,
      ),
    setPrice: ({ meter, unitAmount, included, label }) =>
      call(
        "set_usage_price",
        {
          meter,
          currency: unitAmount.currency,
          unit_amount: amountText(unitAmount),
          included: included ?? 0,
          label,
        },
        () => undefined,
      ),
    billPeriod: ({
      organizationId,
      periodStart,
      periodEnd,
      currency,
      invoice,
    }) =>
      call(
        "bill_usage_period",
        {
          tenant: organizationId,
          period_start: periodStart.toString(),
          period_end: periodEnd.toString(),
          currency,
          attrs: invoice,
        },
        (value) => {
          const row = isRecord(value) ? value : {};

          return {
            invoiceId: optionalText(row["invoice_id"]),
            created: row["created"] === true,
            lines: numberOf(row["lines"]),
          };
        },
      ),
    purgeHistory,
    purgeEvents,
    purgeJob:
      (jobOptions = {}) =>
      async () => ({
        history: await purgeHistory(jobOptions.history).orThrow(),
        events: await purgeEvents(jobOptions.events).orThrow(),
      }),
    startLease: ({
      organizationId,
      meter,
      capQuantity,
      expiresAt,
      idempotencyKey,
      source,
      metadata,
      actor,
    }) =>
      call(
        "start_usage_lease",
        {
          tenant: organizationId,
          meter,
          cap_quantity: capQuantity,
          expires_at:
            typeof expiresAt === "string" ? expiresAt : expiresAt.toString(),
          idempotency_key: idempotencyKey,
          source,
          metadata,
          actor,
        },
        (value) => leaseOf(value, "start_usage_lease"),
      ),
    settleLease: ({ leaseId, actualQuantity }) =>
      call(
        "settle_usage_lease",
        { lease_id: leaseId, actual_quantity: actualQuantity },
        (value) => {
          const row = recordOf(value, "settle_usage_lease");
          const used = optionalNumber(row["used"]);
          const today = optionalNumber(row["today"]);

          return {
            ...leaseOf(value, "settle_usage_lease"),
            settled: row["settled"] === true,
            ...(typeof row["recorded"] === "boolean"
              ? { recorded: row["recorded"] }
              : {}),
            ...(used === undefined ? {} : { used }),
            ...(today === undefined ? {} : { today }),
          };
        },
      ),
    sweepExpiredLeases: (sweepOptions = {}) =>
      call(
        "sweep_expired_usage_leases",
        { batch: sweepOptions.batch },
        (value) => Number(value ?? 0),
      ),
    record: ({ organizationId, meter, ...record }) =>
      call("record_usage", args(organizationId, meter, record), recordedOf),
    track: ({ organizationId, meter, subject, ...trackOptions }) =>
      call(
        "track_usage",
        {
          tenant: organizationId,
          meter,
          subject,
          period: trackOptions.period ?? "month",
        },
        recordedOf,
      ),
    refresh: (meter) =>
      call("usage_refresh", { meter }, (value) => Number(value ?? 0)),
    consume: ({ organizationId, meter, ...record }) =>
      call("consume_quota", args(organizationId, meter, record), recordedOf),
    recordMany: batch(false),
    consumeMany: batch(true),
    current,
    overview: (organizationId) =>
      call("usage_overview", { tenant: organizationId }, (value) =>
        (Array.isArray(value) ? value : []).map(statusOf),
      ),
    remaining: ({ organizationId, meter }) =>
      call("usage_remaining", { tenant: organizationId, meter }, (value) =>
        optionalNumber(recordOf(value, "usage_remaining")["remaining"]),
      ),
    history: ({ organizationId, ...list }) =>
      call(
        "usage_history",
        {
          tenant: organizationId,
          meter: list.meter,
          max_rows: list.limit ?? 100,
          before_id: pageOf(list).cursor,
        },
        (value) =>
          (Array.isArray(value) ? value.filter(isRecord) : []).map((row) => ({
            id: numberOf(row["id"]),
            meter: textOf(row["meter"]),
            quantity: numberOf(row["quantity"]),
            actor: optionalText(row["actor"]),
            source: optionalText(row["source"]),
            metadata: isRecord(row["metadata"]) ? row["metadata"] : {},
            recordedAt: toInstant(textOf(row["recorded_at"])),
          })),
      ),
    breakdown: ({ organizationId, meter }) =>
      call("usage_breakdown", { tenant: organizationId, meter }, (value) =>
        (Array.isArray(value) ? value.filter(isRecord) : []).map((row) => ({
          actor: optionalText(row["actor"]),
          source: optionalText(row["source"]),
          quantity: numberOf(row["quantity"]),
        })),
      ),
    canConsume: ({ organizationId, meter, quantity = 1 }) =>
      hooked
        .remaining({ organizationId, meter })
        .map((left) => left === undefined || left >= quantity),
    meters: () =>
      call("usage_meters", {}, (value) => {
        const row = isRecord(value) ? value : {};

        return Object.fromEntries(
          Object.entries(row).map(([meter, info]) => [
            meter,
            meterInfo(isRecord(info) ? info : {}),
          ]),
        );
      }),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Usage = withBlockHooks(client, options.hooks, {
    block: "usage",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}

export interface ReportUsageOptions {
  /**
   * A service-role transport: the reporting functions are granted to
   * `service_role` only.
   */
  readonly transport: BlockTransport;
  readonly stripe: StripeSource;
  readonly schema?: string;
  /**
   * The Stripe meter's `event_name` for each meter to report. The database
   * reads only these meters. Default: every meter, under its own name.
   */
  readonly eventNames?: Readonly<Record<string, string>>;
  /**
   * The Stripe customer of each tenant with unreported usage, in one call.
   * Default: `tenant_stripe_customer()` from the `entitlements` module
   * (`config.entitlements.customer`), else the `billing` block's customers.
   */
  readonly customers?: (
    organizationIds: readonly string[],
  ) => Promise<ReadonlyMap<string, string>>;
  /** Counters per run, default 500. */
  readonly batch?: number;
  readonly maxAgeDays?: number;
  /**
   * Send only the usage above the tenant's quota (the allowance its plan
   * includes) in each quota window, instead of every unit. A meter without a
   * quota sends everything, and one with an unlimited quota sends nothing.
   */
  readonly overage?: boolean;
}

const REPORT_CONCURRENCY = 8;

interface PendingReport {
  readonly organizationId: string;
  readonly meter: string;
  readonly day: string;
  readonly value: number;
  readonly delta: number;
  readonly eventName: string;
  readonly customer: string;
  readonly identifier: string;
}

export interface ReportUsageResult {
  /**
   * Meter events sent; usage inside the quota with `overage` is marked without
   * one.
   */
  readonly reported: number;
  /**
   * Counters left for a later run: no customer, or no event name. They don't
   * hold up the other counters of the batch.
   */
  readonly skipped: number;
  readonly skippedMeters: string[];
  readonly skippedTenants: number;
  readonly expired: number;
  readonly customerErrors: number;
}

interface UsageScope {
  readonly meters: readonly string[];
  readonly tenants: readonly string[];
}

const textsOf = (value: unknown): string[] =>
  Array.isArray(value) ? value.map(String) : [];

const scopeOf = (value: unknown): UsageScope => {
  const row = isRecord(value) ? value : {};

  return { meters: textsOf(row["meters"]), tenants: textsOf(row["tenants"]) };
};

/**
 * Sends unreported usage to Stripe as meter events, one per counter and delta.
 * The event `identifier` is the tenant, meter, day and new total, so a run that
 * fails after sending and before marking resends the same event, and Stripe
 * drops the duplicate. Run it from a job or a cron route.
 */
export async function reportUsageToStripe(
  options: ReportUsageOptions,
): Promise<ReportUsageResult> {
  const call = blockCall(options.transport, options.schema);
  const stripe = await lazyStripe(options.stripe)();
  const maxAgeDays = options.maxAgeDays;
  const resolved = new Map<string, string>();
  let customerErrors = 0;

  const meters = options.eventNames
    ? Object.keys(options.eventNames)
    : undefined;

  let tenants: string[] | undefined;

  if (options.customers !== undefined) {
    const scope = await call(
      "unreported_usage_scope",
      { max_age_days: maxAgeDays },
      scopeOf,
    ).orThrow();

    try {
      for (const [id, customer] of await options.customers(scope.tenants)) {
        resolved.set(id, customer);
      }
    } catch {
      customerErrors += scope.tenants.length;
    }

    tenants = scope.tenants.filter((id) => resolved.has(id));
  }

  const report = await call(
    "reportable_usage",
    {
      max_rows: options.batch ?? 500,
      meters,
      tenants,
      max_age_days: maxAgeDays,
    },
    (value) => recordOf(value, "reportable_usage"),
  ).orThrow();

  const eventNameOf = (meter: string): string | undefined =>
    options.eventNames ? options.eventNames[meter] : meter;

  const sends: PendingReport[] = [];
  const quiet: Record<string, unknown>[] = [];
  let skipped = numberOf(report["skipped"] ?? 0);

  for (const row of recordsOf(report["rows"], "reportable_usage")) {
    const organizationId = textOf(tenantOf(row));
    const meter = textOf(row["meter"]);
    const eventName = eventNameOf(meter);

    const customer =
      resolved.get(organizationId) ?? optionalText(row["customer"]);

    if (eventName === undefined || customer === undefined) {
      skipped += 1;
      continue;
    }

    const day = textOf(row["day"]).slice(0, 10);
    const value = numberOf(row["value"]);
    const previous = numberOf(row["reported_value"]);
    const included = optionalNumber(row["included"]);
    const before = numberOf(row["window_before"] ?? 0);

    const delta =
      options.overage === true && row["unlimited"] === true
        ? 0
        : options.overage === true && included !== undefined
          ? Math.max(0, before + value - included) -
            Math.max(0, before + previous - included)
          : value - previous;

    if (delta <= 0) {
      quiet.push({ organization_id: organizationId, meter, day, value });
      continue;
    }

    sends.push({
      organizationId,
      meter,
      day,
      value,
      delta,
      eventName,
      customer,
      identifier: `${organizationId}:${meter}:${day}:${String(value)}`,
    });
  }

  const mark = async (entries: readonly Record<string, unknown>[]) => {
    if (entries.length > 0) {
      await call(
        "mark_usage_reported_batch",
        { entries: JSON.stringify(entries) },
        () => undefined,
      ).orThrow();
    }
  };

  await mark(quiet);

  let reported = 0;

  for (let start = 0; start < sends.length; start += REPORT_CONCURRENCY) {
    const chunk = sends.slice(start, start + REPORT_CONCURRENCY);
    const done: Record<string, unknown>[] = [];
    let failure: { cause: unknown } | undefined;

    await eachLimit(chunk, REPORT_CONCURRENCY, async (pending) => {
      try {
        await stripe.billing.meterEvents.create(
          {
            event_name: pending.eventName,
            payload: {
              stripe_customer_id: pending.customer,
              value: String(pending.delta),
            },
            identifier: pending.identifier,
            timestamp: Math.floor(
              Math.min(Date.now(), Date.parse(`${pending.day}T23:59:59Z`)) /
                1000,
            ),
          },
          { idempotencyKey: pending.identifier },
        );
        done.push({
          organization_id: pending.organizationId,
          meter: pending.meter,
          day: pending.day,
          value: pending.value,
        });
      } catch (cause) {
        failure ??= { cause };
      }
    });

    await mark(done);
    reported += done.length;

    if (failure !== undefined) {
      throw failure.cause;
    }
  }

  return {
    reported,
    skipped,
    skippedMeters: textsOf(report["skippedMeters"]),
    skippedTenants: numberOf(report["skippedTenants"] ?? 0),
    expired: numberOf(report["expired"] ?? 0),
    customerErrors,
  };
}
