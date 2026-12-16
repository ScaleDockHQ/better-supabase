import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";

import {
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../../core/block-helpers.ts";

/** One raw point from a device. */
export interface TelemetryInputPoint {
  /** The device's id, such as a serial number. Up to 200 characters. */
  readonly device: string;
  /** The metric's name, such as `oil_temperature`. */
  readonly metric: string;
  readonly value: number;
  readonly at: Temporal.Instant | Date;
}

export interface TelemetryIngestResult {
  readonly inserted: number;
  /** Points that were stored before: the same device, metric and time. */
  readonly duplicates: number;
  /** Points from the future, or older than the retention. */
  readonly skipped: number;
  /** The batch key was used before, and these are the first call's counts. */
  readonly replayed: boolean;
}

/** The latest value of a device's metric. */
export interface TelemetryLatest {
  readonly device: string;
  readonly metric: string;
  readonly value: number;
  readonly at: Temporal.Instant;
}

export interface TelemetrySeriesPoint {
  readonly at: Temporal.Instant;
  readonly value: number;
}

export interface TelemetryBucketStats {
  readonly bucket: Temporal.Instant;
  readonly count: number;
  readonly min: number;
  readonly max: number;
  readonly avg: number;
}

export interface TelemetrySeriesInput {
  readonly organizationId: string;
  readonly device: string;
  readonly metric: string;
  readonly since: Temporal.Instant;
  /** Excluded. Defaults to now. */
  readonly until?: Temporal.Instant;
  /** The newest this many, 1000 by default and at most 10,000. */
  readonly limit?: number;
}

/** Raw device points (`options.telemetry`). */
export interface ObservationTelemetry {
  /**
   * Service role only. Stores up to 5,000 points. With `batchKey` a retry of
   * the same batch answers what the first call answered; without one, or after
   * a week, the points themselves are still kept once.
   */
  ingest(input: {
    readonly organizationId: string;
    readonly points: readonly TelemetryInputPoint[];
    readonly batchKey?: string;
  }): AsyncResult<TelemetryIngestResult>;
  /** Needs `observations.read`. Of every device, or of `devices`. */
  latest(input: {
    readonly organizationId: string;
    readonly devices?: readonly string[];
  }): AsyncResult<readonly TelemetryLatest[]>;
  /** Needs `observations.read`. The points of one metric, oldest first. */
  series(
    input: TelemetrySeriesInput,
  ): AsyncResult<readonly TelemetrySeriesPoint[]>;
  /** Needs `observations.read`. Minimum, maximum and average per UTC bucket. */
  buckets(
    input: TelemetrySeriesInput & {
      readonly bucket: "minute" | "hour" | "day" | "week" | "month";
    },
  ): AsyncResult<readonly TelemetryBucketStats[]>;
}

const instant = (value: unknown): Temporal.Instant =>
  requiredInstant(value, "at");

function seriesArgs(
  input: TelemetrySeriesInput,
  bucket: string | null,
): Record<string, unknown> {
  return {
    tenant: input.organizationId,
    device: input.device,
    metric: input.metric,
    since: input.since.toString(),
    ...(input.until === undefined ? {} : { until: input.until.toString() }),
    bucket,
    limit: input.limit ?? 1000,
  };
}

/** `observations.telemetry` over the block's call. */
export function observationTelemetry(call: BlockCall): ObservationTelemetry {
  return {
    ingest: ({ organizationId, points, batchKey }) =>
      call(
        "ingest_telemetry",
        {
          tenant: organizationId,
          points: points.map(({ device, metric, value, at }) => ({
            device,
            metric,
            value,
            at: at instanceof Date ? at.toISOString() : at.toString(),
          })),
          batch_key: batchKey ?? null,
        },
        (value): TelemetryIngestResult => {
          const row = recordOf(value, "ingest_telemetry");

          return {
            inserted: Number(row["inserted"]),
            duplicates: Number(row["duplicates"]),
            skipped: Number(row["skipped"]),
            replayed: row["replayed"] === true,
          };
        },
      ),
    latest: ({ organizationId, devices }) =>
      call(
        "latest_telemetry",
        { tenant: organizationId, devices: devices ?? null },
        (value) =>
          recordsOf(value, "latest_telemetry").map((row) => ({
            device: textOf(row["device"]),
            metric: textOf(row["metric"]),
            value: Number(row["value"]),
            at: instant(row["at"]),
          })),
      ),
    series: (input) =>
      call("telemetry_series", seriesArgs(input, null), (value) =>
        recordsOf(value, "telemetry_series").map((row) => ({
          at: instant(row["at"]),
          value: Number(row["value"]),
        })),
      ),
    buckets: ({ bucket, ...input }) =>
      call("telemetry_series", seriesArgs(input, bucket), (value) =>
        recordsOf(value, "telemetry_series").map((row) => ({
          bucket: instant(row["bucket"]),
          count: Number(row["count"]),
          min: Number(row["min"]),
          max: Number(row["max"]),
          avg: Number(row["avg"]),
        })),
      ),
  };
}
