import { describe, expect, it } from "vitest";

import {
  createWarehouse,
  nextTyreSwapOn,
} from "../../../src/blocks/warehouse/index.ts";
import { temporal } from "../../../src/core/temporal-required.ts";
import { fieldsTransport } from "../fields-transport.ts";

const SET = {
  id: "s1",
  organizationId: "org-1",
  assetId: "car1",
  label: "Winter 2026",
  season: "winter",
  size: "205/55R16",
  treadDepthMm: "1.5",
  measuredOn: "2026-10-20",
  stored: true,
  storageLabel: "Rack 4, shelf 2",
  storedOn: "2026-10-20",
  swapDueOn: "2026-11-01",
  belowMinimum: true,
  swapDue: false,
};

describe("tyre hotel client", () => {
  it("saves, lists and reminds", async () => {
    const t = fieldsTransport({
      save_tyre_set: () => SET,
      list_tyre_sets: () => [SET],
      list_tyre_swaps_due: () => [SET],
      delete_tyre_set: () => true,
    });

    const warehouse = createWarehouse({ transport: t, tenant: "org-1" });
    const date = temporal().PlainDate.from("2026-11-01");

    const saved = await warehouse
      .saveTyreSet({
        assetId: "car1",
        label: "Winter 2026",
        season: "winter",
        treadDepthMm: 1.5,
        stored: true,
        storageLabel: "Rack 4, shelf 2",
        swapDueOn: date,
      })
      .orThrow();

    const all = await warehouse.tyreSets({ assetId: "car1" }).orThrow();
    const due = await warehouse.tyreSwapsDue({ daysAhead: 7 }).orThrow();

    expect(saved).toMatchObject({
      label: "Winter 2026",
      treadDepthMm: "1.5",
      belowMinimum: true,
      storageLabel: "Rack 4, shelf 2",
    });
    expect(saved.swapDueOn?.toString()).toBe("2026-11-01");
    expect(all).toHaveLength(1);
    expect(due).toHaveLength(1);
    expect(await warehouse.deleteTyreSet("s1").orThrow()).toBe(true);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      input: {
        assetId: "car1",
        label: "Winter 2026",
        season: "winter",
        treadDepthMm: 1.5,
        stored: true,
        storageLabel: "Rack 4, shelf 2",
        swapDueOn: "2026-11-01",
      },
    });
    expect(t.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      filters: { assetId: "car1" },
    });
    expect(t.calls[2]?.[1]).toEqual({ tenant: "org-1", days_ahead: 7 });
  });

  it("keeps an explicit null so a value can be cleared", async () => {
    const t = fieldsTransport({ save_tyre_set: () => SET });

    await createWarehouse({ transport: t, tenant: "org-1" })
      .saveTyreSet({ id: "s1", swapDueOn: null, stored: false })
      .orThrow();

    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      input: { id: "s1", swapDueOn: null, stored: false },
    });
  });

  it("reads a bare set and uses the default filters and window", async () => {
    const bare = {
      id: "s2",
      organizationId: "org-1",
      assetId: "car1",
      label: "Summer",
      season: "summer",
    };

    const t = fieldsTransport({
      list_tyre_sets: () => [bare],
      list_tyre_swaps_due: () => [],
    });

    const warehouse = createWarehouse({ transport: t, tenant: "org-1" });
    const [set] = await warehouse.tyreSets().orThrow();

    expect(set).toEqual({
      ...bare,
      stored: false,
      belowMinimum: false,
      swapDue: false,
    });
    expect(await warehouse.tyreSwapsDue().orThrow()).toEqual([]);
    expect(t.calls[0]?.[1]).toEqual({ tenant: "org-1", filters: {} });
    expect(t.calls[1]?.[1]).toEqual({ tenant: "org-1", days_ahead: 14 });
  });

  it("finds the next swap date of a season", () => {
    const from = temporal().PlainDate.from("2026-10-20");

    expect(nextTyreSwapOn("winter", from)?.toString()).toBe("2026-11-01");
    expect(nextTyreSwapOn("summer", from)?.toString()).toBe("2027-04-01");
    expect(nextTyreSwapOn("all_season", from)).toBeUndefined();
    expect(nextTyreSwapOn("summer", from, { summerOn: 3 })?.toString()).toBe(
      "2027-03-01",
    );
    expect(() => nextTyreSwapOn("summer", from, { summerOn: 13 })).toThrow(
      RangeError,
    );
  });
});
