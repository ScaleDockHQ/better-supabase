import { portOf } from "../../core/block-helpers.ts";
import { temporal } from "../../core/temporal-required.ts";

/** The registration of a vehicle as a vehicle registry reports it. */
export interface VehicleRecord {
  /** Upper case, without dashes or spaces. */
  readonly plate: string;
  readonly make?: string;
  readonly model?: string;
  readonly colour?: string;
  readonly vin?: string;
  readonly firstRegisteredOn?: Temporal.PlainDate;
  /** The date the APK runs out. */
  readonly apkExpiresOn?: Temporal.PlainDate;
}

/** An APK inspection or an OKR registration to report to the registry. */
export interface VehicleReportRequest {
  /** `apk` is the periodic inspection, `okr` the registration of a sale. */
  readonly kind: "apk" | "okr";
  /** Normalised: upper case, without dashes or spaces. */
  readonly plate: string;
  readonly performedOn: Temporal.PlainDate;
  /** The date the new APK runs out, for an APK report. */
  readonly apkExpiresOn?: Temporal.PlainDate;
  /** The buyer, for an OKR report. */
  readonly newOwnerId?: string;
}

/** What the registry answered to a report. */
export interface VehicleReportReceipt {
  readonly status: "reported" | "rejected";
  /** The registry's own reference for an accepted report. */
  readonly reference?: string;
  /** Why the registry refused the report. */
  readonly message?: string;
}

/**
 * The port to a vehicle registry, such as the Dutch RDW. An adapter package
 * implements it; `fakeVehicleRegistry` serves tests. Looking a plate up and
 * reporting an APK or OKR never throw for a business refusal: a refused report
 * comes back as `status: "rejected"` with a message.
 */
export interface VehicleRegistryPort {
  readonly apiVersion: 1;
  readonly name: string;
  /** The vehicle with `plate`, or `undefined` when the registry doesn't know it. */
  lookup(plate: string): Promise<VehicleRecord | undefined>;
  report(request: VehicleReportRequest): Promise<VehicleReportReceipt>;
}

/** Checks the registry's `apiVersion` before using it. */
export function vehicleRegistryOf(
  registry: VehicleRegistryPort,
): VehicleRegistryPort {
  portOf(`vehicle registry "${registry.name}"`, "vehicle registry", registry);

  return registry;
}

/** Upper-cases a plate and drops dashes and spaces: `ab-12 cd` is `AB12CD`. */
export function normalizePlate(plate: string): string {
  return plate.replaceAll(/[\s-]/gu, "").toUpperCase();
}

export type ApkStatus = "valid" | "expiring" | "expired" | "unknown";

/**
 * Where a vehicle stands on its APK at `today`: `expired` after the date,
 * `expiring` within `warnDays` (default 30), `unknown` without a date.
 */
export function apkStatus(
  vehicle: { readonly apkExpiresOn?: Temporal.PlainDate },
  today: Temporal.PlainDate,
  warnDays = 30,
): ApkStatus {
  const { apkExpiresOn } = vehicle;

  if (apkExpiresOn === undefined) {
    return "unknown";
  }

  const days = today.until(apkExpiresOn, { largestUnit: "day" }).days;

  if (days < 0) {
    return "expired";
  }

  return days <= warnDays ? "expiring" : "valid";
}

/**
 * A period of ownership, newest or oldest first; `endedAt` is open while it
 * runs.
 */
export interface OwnershipPeriodLike<Owner> {
  readonly owner?: Owner;
  readonly startedAt: Temporal.Instant;
  readonly endedAt?: Temporal.Instant;
}

/**
 * The period that held the vehicle at `at`: it started at or before `at` and
 * had not ended by then. The end is exclusive, so a hand-over at `at` belongs
 * to the new owner.
 */
export function periodAt<Period extends OwnershipPeriodLike<unknown>>(
  periods: readonly Period[],
  at: Temporal.Instant,
): Period | undefined {
  const { Instant } = temporal();

  return periods.find(
    (period) =>
      Instant.compare(period.startedAt, at) <= 0 &&
      (period.endedAt === undefined || Instant.compare(at, period.endedAt) < 0),
  );
}

/** The owner at `at`, or `undefined` for stock or before the first period. */
export function ownerAt<Owner>(
  periods: readonly OwnershipPeriodLike<Owner>[],
  at: Temporal.Instant,
): Owner | undefined {
  return periodAt(periods, at)?.owner;
}

/** What `fakeVehicleRegistry` takes. */
export interface FakeVehicleRegistryOptions {
  /** The vehicles the registry knows, by any plate notation. */
  readonly vehicles?: readonly VehicleRecord[];
  /** Plates whose reports the registry refuses, with the message. */
  readonly rejectPlates?: Readonly<Record<string, string>>;
}

/** An in-memory registry that records the reports it receives. */
export interface FakeVehicleRegistry extends VehicleRegistryPort {
  readonly reports: readonly VehicleReportRequest[];
}

/** A registry for tests: known vehicles, and a log of the reports sent to it. */
export function fakeVehicleRegistry(
  options: FakeVehicleRegistryOptions = {},
): FakeVehicleRegistry {
  const vehicles = new Map(
    (options.vehicles ?? []).map((vehicle) => [
      normalizePlate(vehicle.plate),
      { ...vehicle, plate: normalizePlate(vehicle.plate) },
    ]),
  );

  const rejected = new Map(
    Object.entries(options.rejectPlates ?? {}).map(([plate, message]) => [
      normalizePlate(plate),
      message,
    ]),
  );

  const reports: VehicleReportRequest[] = [];

  return {
    apiVersion: 1,
    name: "fake",
    reports,
    lookup: (plate) => Promise.resolve(vehicles.get(normalizePlate(plate))),
    report: (request) => {
      const plate = normalizePlate(request.plate);
      const refusal = rejected.get(plate);

      if (refusal !== undefined) {
        return Promise.resolve({ status: "rejected", message: refusal });
      }

      if (!vehicles.has(plate)) {
        return Promise.resolve({
          status: "rejected",
          message: `unknown plate ${plate}`,
        });
      }

      reports.push({ ...request, plate });

      return Promise.resolve({
        status: "reported",
        reference: `fake-${reports.length}`,
      });
    },
  };
}
