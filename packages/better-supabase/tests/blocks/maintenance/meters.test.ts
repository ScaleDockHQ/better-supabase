import { describe, expect, it } from "vitest";

import { createMaintenance } from "../../../src/blocks/maintenance/index.ts";
import { temporal } from "../../../src/core/temporal-required.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-29T10:00:00Z";

const METER = {
  id: "m1",
  organizationId: "org-1",
  name: "Odometer",
  unit: "km",
  assetId: "a1",
  assetUnit: "km",
  reading: "0",
  total: "166200",
  readAt: AT,
  createdAt: AT,
};

const READING = {
  id: "r2",
  meterId: "m1",
  value: "0",
  readAt: AT,
  readBy: "u1",
  replaced: true,
  reason: "Odometer replaced",
  correctsId: "r1",
  voidedAt: AT,
  voidedBy: "u2",
};

describe("maintenance meters", () => {
  it("follows the asset's unit only when it is asked to", async () => {
    const t = fieldsTransport({ create_maintenance_meter: () => METER });

    const maintenance = createMaintenance({ transport: t, tenant: "org-1" });

    const input = { name: "Odometer", unit: "km", assetId: "a1" };

    const meter = await maintenance.createMeter(input).orThrow();

    await maintenance
      .createMeter({ ...input, assetUnit: "kilometres" })
      .orThrow();
    await maintenance.createMeter({ ...input, assetUnit: null }).orThrow();

    expect(meter).toMatchObject({ assetUnit: "km", total: "166200" });
    expect(t.calls.map((call) => call[1]["asset_unit"])).toEqual([
      undefined,
      "kilometres",
      "",
    ]);
  });

  it("corrects, takes back and replaces with a reason", async () => {
    const t = fieldsTransport({
      correct_meter_reading: () => METER,
      replace_maintenance_meter: () => METER,
      follow_asset_readings: () => METER,
    });

    const maintenance = createMaintenance({ transport: t, tenant: "org-1" });

    await maintenance
      .correctReading({ readingId: "r1", value: 10.5, reason: "Typo" })
      .orThrow();
    await maintenance
      .correctReading({ readingId: "r1", value: null, reason: "Spike" })
      .orThrow();
    await maintenance
      .replaceMeter({ meterId: "m1", reason: "Broken" })
      .orThrow();
    await maintenance
      .replaceMeter({
        meterId: "m1",
        reason: "Broken",
        startValue: 5,
        finalValue: "166200",
        replacedAt: temporal().Instant.from(AT),
      })
      .orThrow();
    await maintenance.followAsset({ meterId: "m1", assetUnit: null }).orThrow();

    expect(t.calls.map((call) => call[1])).toEqual([
      { reading_id: "r1", value: "10.5", reason: "Typo" },
      { reading_id: "r1", value: null, reason: "Spike" },
      {
        meter_id: "m1",
        reason: "Broken",
        start_value: "0",
        final_value: null,
        replaced_at: null,
      },
      {
        meter_id: "m1",
        reason: "Broken",
        start_value: "5",
        final_value: "166200",
        replaced_at: AT,
      },
      { meter_id: "m1", asset_unit: null },
    ]);
  });

  it("lists the readings with what was corrected", async () => {
    const t = fieldsTransport({
      list_meter_readings: () => [
        READING,
        { id: "r1", meterId: "m1", value: "9", readAt: AT },
      ],
    });

    const [corrected, plain] = await createMaintenance({
      transport: t,
      tenant: "org-1",
    })
      .listReadings({ meterId: "m1", voided: true, limit: 2 })
      .orThrow();

    expect(t.calls[0]?.[1]).toEqual({
      meter_id: "m1",
      filters: { voided: true, limit: 2 },
    });
    expect(corrected).toMatchObject({
      replaced: true,
      reason: "Odometer replaced",
      correctsId: "r1",
      voidedBy: "u2",
    });
    expect(plain).toEqual({
      id: "r1",
      meterId: "m1",
      value: "9",
      readAt: temporal().Instant.from(AT),
      replaced: false,
    });
  });
});
