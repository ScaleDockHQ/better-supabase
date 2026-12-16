import type { DbError } from "../../core/errors.ts";
import type { BlockProblemOptions } from "../../core/problem.ts";
import type { Result } from "../../core/result.ts";
import type { Maintenance } from "./maintenance.ts";

import { getBodyCapped } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import {
  methodNotAllowed,
  problemResponse,
  toProblem,
} from "../../core/problem.ts";
import { err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";

/** One reading from a device. */
export interface TelemetryPoint {
  /** The device's id, such as an asset id or a serial number. */
  readonly device: string;
  /** The metric's name, such as `run_hours`. */
  readonly metric: string;
  readonly value: number;
  readonly at: Date;
}

/**
 * Reads the plain JSON batch a gateway posts: `{ "points": [{ "device",
 * "metric", "value", "time" }] }`, where `time` is an ISO 8601 string or epoch
 * milliseconds. A point that is not valid fails the whole batch, so a gateway
 * never believes a partly stored batch was fine.
 */
export function parseTelemetryPoints(
  body: unknown,
  limit = 1000,
): Result<readonly TelemetryPoint[]> {
  const list = isRecord(body) ? body["points"] : undefined;

  if (!Array.isArray(list)) {
    return err(dbError("invalid_input", "The batch has no points list"));
  }

  if (list.length > limit) {
    return err(
      dbError("invalid_input", `A batch holds at most ${limit} points`),
    );
  }

  const points: TelemetryPoint[] = [];

  for (const [index, item] of list.entries()) {
    const device = isRecord(item) ? item["device"] : undefined;
    const metric = isRecord(item) ? item["metric"] : undefined;
    const value = isRecord(item) ? item["value"] : undefined;
    const time = isRecord(item) ? item["time"] : undefined;

    const at =
      typeof time === "string" || typeof time === "number"
        ? new Date(time)
        : undefined;

    if (
      typeof device !== "string" ||
      device === "" ||
      typeof metric !== "string" ||
      metric === "" ||
      typeof value !== "number" ||
      !Number.isFinite(value) ||
      at === undefined ||
      Number.isNaN(at.getTime())
    ) {
      return err(
        dbError("invalid_input", `Point ${index} is not a valid reading`),
      );
    }

    points.push({ device, metric, value, at });
  }

  return ok(points);
}

function otlpAttribute(
  attributes: unknown,
  keys: readonly string[],
): string | undefined {
  for (const attribute of Array.isArray(attributes) ? attributes : []) {
    if (
      isRecord(attribute) &&
      typeof attribute["key"] === "string" &&
      keys.includes(attribute["key"]) &&
      isRecord(attribute["value"]) &&
      typeof attribute["value"]["stringValue"] === "string"
    ) {
      return attribute["value"]["stringValue"];
    }
  }

  return undefined;
}

/**
 * Reads gauge and sum data points from an OTLP/HTTP JSON metrics export. The
 * device is the resource attribute `device.id`, or else `service.instance.id`;
 * a resource with neither is skipped. Histograms are not readings and are
 * skipped too.
 */
export function parseOtlpMetrics(body: unknown): readonly TelemetryPoint[] {
  const points: TelemetryPoint[] = [];
  const resources = isRecord(body) ? body["resourceMetrics"] : undefined;

  for (const resource of Array.isArray(resources) ? resources : []) {
    const device = otlpAttribute(
      isRecord(resource) && isRecord(resource["resource"])
        ? resource["resource"]["attributes"]
        : undefined,
      ["device.id", "service.instance.id"],
    );

    if (device === undefined || !isRecord(resource)) {
      continue;
    }

    for (const scope of Array.isArray(resource["scopeMetrics"])
      ? resource["scopeMetrics"]
      : []) {
      for (const metric of isRecord(scope) && Array.isArray(scope["metrics"])
        ? scope["metrics"]
        : []) {
        const data = isRecord(metric)
          ? (metric["gauge"] ?? metric["sum"])
          : undefined;

        if (
          !isRecord(metric) ||
          typeof metric["name"] !== "string" ||
          !isRecord(data) ||
          !Array.isArray(data["dataPoints"])
        ) {
          continue;
        }

        for (const point of data["dataPoints"]) {
          if (!isRecord(point)) {
            continue;
          }

          // OTLP JSON writes 64-bit integers as strings.
          const raw = point["asDouble"] ?? point["asInt"];
          const value = typeof raw === "string" ? Number(raw) : raw;
          const nanos = point["timeUnixNano"];

          const millis =
            typeof nanos === "string" || typeof nanos === "number"
              ? Number(BigInt(nanos) / 1_000_000n)
              : undefined;

          if (
            typeof value === "number" &&
            Number.isFinite(value) &&
            millis !== undefined
          ) {
            points.push({
              device,
              metric: metric["name"],
              value,
              at: new Date(millis),
            });
          }
        }
      }
    }
  }

  return points;
}

/** A failed meter update in a summary. */
export interface TelemetryError {
  readonly meterId: string;
  readonly error: DbError;
}

export interface TelemetrySummary {
  /** Points that mapped to a meter. */
  readonly accepted: number;
  /** Points `meterFor` returned no meter for. */
  readonly unmapped: number;
  /** Meters whose reading was written. */
  readonly updated: readonly string[];
  readonly failures: readonly TelemetryError[];
}

export interface TelemetryIngestOptions {
  readonly maintenance: Pick<Maintenance, "recordReading">;
  /**
   * The meter a device's metric feeds, or `undefined` to ignore the point. Look
   * the id up from your own table, or from `meterPage` (a meter's `assetId`
   * ties it to an asset).
   */
  readonly meterFor: (device: string, metric: string) => string | undefined;
}

/** Whether a point is later than another, or higher at the same time. */
function isLater(point: TelemetryPoint, other: TelemetryPoint): boolean {
  const delta = point.at.getTime() - other.at.getTime();

  return delta > 0 || (delta === 0 && point.value > other.value);
}

function decimal(value: number): string {
  const text = String(value);

  return text.includes("e") ? value.toFixed(6) : text;
}

/**
 * Writes a batch as meter readings. The latest point per meter wins, so a spike
 * earlier in the batch never becomes the reading. A meter whose stored reading
 * is higher than the batch's refuses it as `recordReading` does, and the
 * summary lists it under `failures` without stopping the others; correct the
 * stored reading with `correctReading` when that one was wrong. Negative values
 * are refused.
 */
export async function ingestTelemetry(
  options: TelemetryIngestOptions,
  points: readonly TelemetryPoint[],
): Promise<TelemetrySummary> {
  const latest = new Map<string, TelemetryPoint>();
  let unmapped = 0;
  let accepted = 0;

  for (const point of points) {
    const meterId = options.meterFor(point.device, point.metric);

    if (meterId === undefined) {
      unmapped += 1;
      continue;
    }

    accepted += 1;

    const current = latest.get(meterId);

    if (
      point.value >= 0 &&
      (current === undefined || isLater(point, current))
    ) {
      latest.set(meterId, point);
    }
  }

  const updated: string[] = [];
  const failures: TelemetryError[] = [];

  for (const [meterId, point] of latest) {
    const result = await options.maintenance.recordReading({
      meterId,
      value: decimal(point.value),
      readAt: temporal().Instant.fromEpochMilliseconds(point.at.getTime()),
    });

    if (result.ok) {
      updated.push(meterId);
    } else {
      failures.push({ meterId, error: result.error });
    }
  }

  return { accepted, unmapped, updated, failures };
}

export interface TelemetryHandlerOptions
  extends TelemetryIngestOptions, BlockProblemOptions {
  /**
   * Checks the caller before the body is read, such as a device token or a
   * signature. There is no default: an ingest endpoint writes to your
   * maintenance data and must not be open.
   */
  readonly authorize: (request: Request) => Promise<boolean>;
  /**
   * Keeps every point before the meters are updated, such as with
   * `observations.telemetry.ingest`. `batchKey` is the request's
   * `Idempotency-Key` header. An error is the response, so the gateway sends
   * the batch again.
   */
  readonly store?: (
    points: readonly TelemetryPoint[],
    batch: { readonly batchKey?: string },
  ) => PromiseLike<Result<unknown>>;
  /** `points` (default) for the gateway JSON, or `otlp` for OTLP/HTTP JSON. */
  readonly format?: "points" | "otlp";
  /** Largest body, in bytes. Default 1,000,000. */
  readonly maxBytes?: number;
  /** `realm` of the Bearer challenge on a 401. Default `telemetry`. */
  readonly realm?: string;
}

/**
 * A Fetch handler for `POST` telemetry. It answers 401 before reading the body,
 * 413 for a large body, 400 for a batch that is not valid and 202 with the
 * summary otherwise (a batch with some failed meters is still 202; the summary
 * lists them).
 */
export function createTelemetryHandler(
  options: TelemetryHandlerOptions,
): (request: Request) => Promise<Response> {
  const maxBytes = options.maxBytes ?? 1_000_000;

  return async (request) => {
    const instance = new URL(request.url).pathname;

    const refuse = (error: DbError): Response =>
      problemResponse(error, {
        instance,
        format: options.problem,
        realm: options.realm ?? "telemetry",
      });

    if (request.method !== "POST") {
      return methodNotAllowed(["POST"], { instance, format: options.problem });
    }

    if (!(await options.authorize(request))) {
      return refuse(
        dbError("unauthorized", "The telemetry request is not authorized", {
          code: "TELEMETRY_UNAUTHORIZED",
        }),
      );
    }

    const text = await getBodyCapped(request, maxBytes);

    if (text === undefined) {
      return refuse(
        dbError(
          "invalid_request",
          `The telemetry body is larger than ${String(maxBytes)} bytes`,
          { status: 413, code: "TELEMETRY_BODY_TOO_LARGE" },
        ),
      );
    }

    let body: unknown;

    try {
      body = JSON.parse(text);
    } catch {
      return refuse(
        dbError("invalid_input", "The telemetry body is not JSON", {
          code: "TELEMETRY_INVALID_JSON",
        }),
      );
    }

    let points: readonly TelemetryPoint[];

    if (options.format === "otlp") {
      points = parseOtlpMetrics(body);
    } else {
      const parsed = parseTelemetryPoints(body);

      if (!parsed.ok) {
        return refuse({
          ...parsed.error,
          hint: parsed.error.hint ?? "TELEMETRY_INVALID_BATCH",
        });
      }

      points = parsed.data;
    }

    const batchKey = request.headers.get("idempotency-key");

    const stored = await options.store?.(
      points,
      batchKey === null ? {} : { batchKey },
    );

    if (stored?.ok === false) {
      return refuse(stored.error);
    }

    const summary = await ingestTelemetry(options, points);

    return Response.json(
      {
        accepted: summary.accepted,
        unmapped: summary.unmapped,
        updated: summary.updated,
        failures: summary.failures.map((failure) => ({
          meterId: failure.meterId,
          message: toProblem(failure.error).detail,
        })),
      },
      { status: 202 },
    );
  };
}
