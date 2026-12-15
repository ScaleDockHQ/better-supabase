import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";

import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import {
  enumOrThrow,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { normalizePlate } from "./vehicle-registry.ts";

export const VEHICLE_REPORT_KINDS = ["apk", "okr"] as const;

export const VEHICLE_REPORT_STATUSES = [
  "pending",
  "reported",
  "rejected",
] as const;

/** The registration of an asset that is a vehicle. */
export interface AssetVehicle {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId: string;
  /** Upper case, without dashes or spaces. */
  readonly plate: string;
  readonly make?: string;
  readonly model?: string;
  readonly colour?: string;
  readonly vin?: string;
  readonly firstRegisteredOn?: Temporal.PlainDate;
  readonly apkExpiresOn?: Temporal.PlainDate;
}

export interface AssetVehicleInput {
  readonly assetId: string;
  readonly plate: string;
  readonly make?: string | null;
  readonly model?: string | null;
  readonly colour?: string | null;
  readonly vin?: string | null;
  readonly firstRegisteredOn?: Temporal.PlainDate | null;
  readonly apkExpiresOn?: Temporal.PlainDate | null;
}

/** An APK or OKR report and whether the registry has it. */
export interface VehicleReport {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId: string;
  readonly kind: (typeof VEHICLE_REPORT_KINDS)[number];
  readonly performedOn: Temporal.PlainDate;
  readonly status: (typeof VEHICLE_REPORT_STATUSES)[number];
  readonly reference?: string;
  readonly message?: string;
}

export interface VehicleReportInput {
  readonly assetId: string;
  readonly kind: VehicleReport["kind"];
  readonly performedOn: Temporal.PlainDate;
  /** Default `pending`: inspected but not reported yet. */
  readonly status?: VehicleReport["status"];
  readonly reference?: string;
  readonly message?: string;
  /** For a reported APK: the new expiry date, copied onto the vehicle. */
  readonly apkExpiresOn?: Temporal.PlainDate;
}

/** The vehicle registry part of the assets client. */
export interface AssetVehicles {
  /**
   * Registers a vehicle for an asset, or updates it. The plate is normalised.
   * Fields left out keep their value. Needs `assets.manage`.
   */
  saveVehicle(input: AssetVehicleInput): AsyncResult<AssetVehicle>;
  /** The vehicle with `plate` in any notation, or `null`. */
  vehicleByPlate(plate: string): AsyncResult<AssetVehicle | null>;
  /** The vehicles by plate; `apkBefore` keeps those whose APK ends earlier. */
  vehicles(filters?: {
    readonly apkBefore?: Temporal.PlainDate;
  }): AsyncResult<readonly AssetVehicle[]>;
  /**
   * Records an APK inspection or an OKR registration, and its state toward the
   * registry. The same asset, kind and date update one report. Needs
   * `assets.manage`.
   */
  recordVehicleReport(input: VehicleReportInput): AsyncResult<VehicleReport>;
  /**
   * The reports, oldest first. `{ status: "pending" }` is the list of APKs and
   * OKRs not reported yet.
   */
  vehicleReports(filters?: {
    readonly status?: VehicleReport["status"];
    readonly kind?: VehicleReport["kind"];
    readonly assetId?: string;
  }): AsyncResult<readonly VehicleReport[]>;
}

function vehicleOf(value: unknown, fn: string): AssetVehicle {
  const row = recordOf(value, fn);
  const make = optionalText(row["make"]);
  const model = optionalText(row["model"]);
  const colour = optionalText(row["colour"]);
  const vin = optionalText(row["vin"]);
  const first = optionalPlainDateOf(row["firstRegisteredOn"]);
  const apk = optionalPlainDateOf(row["apkExpiresOn"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    assetId: textOf(row["assetId"]),
    plate: textOf(row["plate"]),
    ...(make === undefined ? {} : { make }),
    ...(model === undefined ? {} : { model }),
    ...(colour === undefined ? {} : { colour }),
    ...(vin === undefined ? {} : { vin }),
    ...(first === undefined ? {} : { firstRegisteredOn: first }),
    ...(apk === undefined ? {} : { apkExpiresOn: apk }),
  };
}

function reportOf(value: unknown, fn: string): VehicleReport {
  const row = recordOf(value, fn);
  const reference = optionalText(row["reference"]);
  const message = optionalText(row["message"]);
  const performedOn = optionalPlainDateOf(row["performedOn"]);

  if (performedOn === undefined) {
    throw new TypeError(`${fn} returned a report without performedOn`);
  }

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    assetId: textOf(row["assetId"]),
    kind: enumOrThrow(row["kind"], VEHICLE_REPORT_KINDS, "vehicle report kind"),
    performedOn,
    status: enumOrThrow(
      row["status"],
      VEHICLE_REPORT_STATUSES,
      "vehicle report status",
    ),
    ...(reference === undefined ? {} : { reference }),
    ...(message === undefined ? {} : { message }),
  };
}

const defined = (entries: Record<string, unknown>): Record<string, unknown> =>
  Object.fromEntries(
    Object.entries(entries).filter(([, value]) => value !== undefined),
  );

const dateText = (
  value: Temporal.PlainDate | null | undefined,
): string | null | undefined =>
  value === null || value === undefined ? value : value.toString();

/** The vehicle methods over a block call; `organization` resolves the tenant. */
export function vehicleClient(
  call: BlockCall,
  organization: () => AsyncResult<string>,
): AssetVehicles {
  return {
    saveVehicle: (input) =>
      organization().andThen((organizationId) =>
        call(
          "save_asset_vehicle",
          {
            tenant: organizationId,
            input: defined({
              ...input,
              plate: normalizePlate(input.plate),
              firstRegisteredOn: dateText(input.firstRegisteredOn),
              apkExpiresOn: dateText(input.apkExpiresOn),
            }),
          },
          (value) => vehicleOf(value, "save_asset_vehicle"),
        ),
      ),
    vehicleByPlate: (plate) =>
      organization().andThen((organizationId) =>
        call("get_asset_vehicle", { tenant: organizationId, plate }, (value) =>
          value === null || value === undefined
            ? null
            : vehicleOf(value, "get_asset_vehicle"),
        ),
      ),
    vehicles: ({ apkBefore } = {}) =>
      organization().andThen((organizationId) =>
        call(
          "list_asset_vehicles",
          {
            tenant: organizationId,
            filters: defined({ apkBefore: apkBefore?.toString() }),
          },
          (value) =>
            recordsOf(value, "list_asset_vehicles").map((row) =>
              vehicleOf(row, "list_asset_vehicles"),
            ),
        ),
      ),
    recordVehicleReport: (input) =>
      organization().andThen((organizationId) =>
        call(
          "record_vehicle_report",
          {
            tenant: organizationId,
            input: defined({
              ...input,
              performedOn: input.performedOn.toString(),
              apkExpiresOn: input.apkExpiresOn?.toString(),
            }),
          },
          (value) => reportOf(value, "record_vehicle_report"),
        ),
      ),
    vehicleReports: (filters = {}) =>
      organization().andThen((organizationId) =>
        call(
          "list_vehicle_reports",
          { tenant: organizationId, filters: defined({ ...filters }) },
          (value) =>
            recordsOf(value, "list_vehicle_reports").map((row) =>
              reportOf(row, "list_vehicle_reports"),
            ),
        ),
      ),
  };
}
