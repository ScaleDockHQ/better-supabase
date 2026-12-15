import { describe, expect, it } from "vitest";

import {
  apkStatus,
  createAssets,
  fakeVehicleRegistry,
  normalizePlate,
  ownerAt,
  vehicleRegistryOf,
} from "../../../src/blocks/assets/index.ts";

const VEHICLE = {
  id: "v1",
  organizationId: "org-1",
  assetId: "a1",
  plate: "AB12CD",
  make: "Ford",
  apkExpiresOn: "2026-12-31",
  firstRegisteredOn: null,
};

const REPORT = {
  id: "r1",
  organizationId: "org-1",
  assetId: "a1",
  kind: "apk",
  performedOn: "2026-12-01",
  status: "pending",
  reference: null,
  message: null,
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

describe("vehicle registry port", () => {
  it("normalises plates and finds them in any notation", async () => {
    const registry = vehicleRegistryOf(
      fakeVehicleRegistry({ vehicles: [{ plate: "ab-12-cd", make: "Ford" }] }),
    );

    expect(normalizePlate(" ab-12 cd ")).toBe("AB12CD");
    expect(await registry.lookup("AB 12 CD")).toMatchObject({
      plate: "AB12CD",
      make: "Ford",
    });
    expect(await registry.lookup("ZZ99ZZ")).toBeUndefined();
  });

  it("logs accepted reports and refuses unknown or rejected plates", async () => {
    const registry = fakeVehicleRegistry({
      vehicles: [{ plate: "AB12CD" }, { plate: "XX11YY" }],
      rejectPlates: { "xx-11-yy": "blocked" },
    });

    const performedOn = Temporal.PlainDate.from("2026-12-01");

    expect(
      await registry.report({ kind: "apk", plate: "ab-12-cd", performedOn }),
    ).toEqual({ status: "reported", reference: "fake-1" });
    expect(
      await registry.report({ kind: "okr", plate: "XX11YY", performedOn }),
    ).toEqual({ status: "rejected", message: "blocked" });
    expect(
      await registry.report({ kind: "apk", plate: "ZZ99ZZ", performedOn }),
    ).toMatchObject({ status: "rejected" });
    expect(registry.reports).toHaveLength(1);
  });

  it("refuses a registry that targets another API version", () => {
    expect(() =>
      vehicleRegistryOf({
        apiVersion: 2,
        name: "x",
        lookup: () => Promise.resolve(undefined),
        report: () => Promise.resolve({ status: "reported" }),
      } as never),
    ).toThrow(/API 2/u);
  });

  it("grades the APK against today", () => {
    const today = Temporal.PlainDate.from("2026-12-14");

    const on = (date: string) => ({
      apkExpiresOn: Temporal.PlainDate.from(date),
    });

    expect(apkStatus({}, today)).toBe("unknown");
    expect(apkStatus(on("2026-12-13"), today)).toBe("expired");
    expect(apkStatus(on("2026-12-14"), today)).toBe("expiring");
    expect(apkStatus(on("2027-01-13"), today)).toBe("expiring");
    expect(apkStatus(on("2027-01-14"), today)).toBe("valid");
    expect(apkStatus(on("2027-01-14"), today, 60)).toBe("expiring");
  });
});

describe("ownerAt", () => {
  const periods = [
    {
      owner: { type: "party", id: "c2" },
      startedAt: at("2026-06-01T00:00:00Z"),
    },
    {
      owner: { type: "party", id: "c1" },
      startedAt: at("2026-01-01T00:00:00Z"),
      endedAt: at("2026-06-01T00:00:00Z"),
    },
    {
      startedAt: at("2025-01-01T00:00:00Z"),
      endedAt: at("2026-01-01T00:00:00Z"),
    },
  ];

  it("returns the owner of the period running at that moment", () => {
    expect(ownerAt(periods, at("2026-03-01T00:00:00Z"))).toEqual({
      type: "party",
      id: "c1",
    });
    expect(ownerAt(periods, at("2026-06-01T00:00:00Z"))).toEqual({
      type: "party",
      id: "c2",
    });
    expect(ownerAt(periods, at("2030-01-01T00:00:00Z"))).toEqual({
      type: "party",
      id: "c2",
    });
  });

  it("returns nothing for stock or before the first period", () => {
    expect(ownerAt(periods, at("2025-06-01T00:00:00Z"))).toBeUndefined();
    expect(ownerAt(periods, at("2024-01-01T00:00:00Z"))).toBeUndefined();
  });
});

describe("assets vehicle client", () => {
  it("saves a vehicle with a normalised plate and reads it by plate", async () => {
    const fake = fakeTransport({
      save_asset_vehicle: VEHICLE,
      get_asset_vehicle: VEHICLE,
      list_asset_vehicles: [VEHICLE],
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const saved = await assets
      .saveVehicle({
        assetId: "a1",
        plate: "ab-12-cd",
        apkExpiresOn: Temporal.PlainDate.from("2026-12-31"),
      })
      .orThrow();

    expect(saved.apkExpiresOn?.toString()).toBe("2026-12-31");
    expect(saved.firstRegisteredOn).toBeUndefined();
    expect((await assets.vehicleByPlate("ab 12 cd").orThrow())?.plate).toBe(
      "AB12CD",
    );
    expect(
      await assets
        .vehicles({ apkBefore: Temporal.PlainDate.from("2027-01-01") })
        .orThrow(),
    ).toHaveLength(1);
    expect(fake.calls[0]).toEqual([
      "save_asset_vehicle",
      {
        tenant: "org-1",
        input: { assetId: "a1", plate: "AB12CD", apkExpiresOn: "2026-12-31" },
      },
    ]);
    expect(fake.calls[2]?.[1]).toEqual({
      tenant: "org-1",
      filters: { apkBefore: "2027-01-01" },
    });
  });

  it("returns null for an unknown plate and lists pending reports", async () => {
    const fake = fakeTransport({
      get_asset_vehicle: null,
      record_vehicle_report: REPORT,
      list_vehicle_reports: [REPORT],
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect(await assets.vehicleByPlate("ZZ99ZZ").orThrow()).toBeNull();

    const report = await assets
      .recordVehicleReport({
        assetId: "a1",
        kind: "apk",
        performedOn: Temporal.PlainDate.from("2026-12-01"),
      })
      .orThrow();

    expect(report).toMatchObject({ kind: "apk", status: "pending" });
    expect(report.reference).toBeUndefined();

    const pending = await assets
      .vehicleReports({ status: "pending" })
      .orThrow();

    expect(pending.map((row) => row.performedOn.toString())).toEqual([
      "2026-12-01",
    ]);
    expect(fake.calls.at(-1)?.[1]).toEqual({
      tenant: "org-1",
      filters: { status: "pending" },
    });
  });

  it("reads every optional vehicle and report field, and refuses a report without a date", async () => {
    const full = {
      ...VEHICLE,
      model: "Focus",
      colour: "blue",
      vin: "WF0XXXGCDX1234567",
      firstRegisteredOn: "2019-03-01",
    };

    const fake = fakeTransport({
      get_asset_vehicle: full,
      list_vehicle_reports: [{ ...REPORT, reference: "R-1", message: "ok" }],
      record_vehicle_report: { ...REPORT, performedOn: null },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });
    const vehicle = await assets.vehicleByPlate("AB-12-CD").orThrow();

    expect(vehicle).toMatchObject({
      model: "Focus",
      colour: "blue",
      vin: "WF0XXXGCDX1234567",
    });
    expect(vehicle?.firstRegisteredOn?.toString()).toBe("2019-03-01");

    const [report] = await assets.vehicleReports().orThrow();

    expect(report).toMatchObject({ reference: "R-1", message: "ok" });
    await expect(
      assets
        .recordVehicleReport({
          assetId: "a1",
          kind: "apk",
          performedOn: Temporal.PlainDate.from("2026-12-01"),
        })
        .orThrow(),
    ).rejects.toThrow("without performedOn");
  });

  it("answers who owned an asset at a date from its history", async () => {
    const fake = fakeTransport({
      asset_ownership_history: [
        {
          id: "o1",
          assetId: "a1",
          ownerType: "party",
          ownerId: "c1",
          ownership: "customer",
          startedAt: "2026-01-01T00:00:00Z",
          endedAt: null,
        },
      ],
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect(
      await assets
        .ownerAt({ assetId: "a1", at: at("2026-03-01T00:00:00Z") })
        .orThrow(),
    ).toEqual({ type: "party", id: "c1" });
    expect(fake.calls[0]).toEqual([
      "asset_ownership_history",
      { asset_id: "a1", page_size: 500 },
    ]);
  });
});
