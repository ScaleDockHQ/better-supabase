import { describe, expect, it } from "vitest";

import type { AssetLocationPatch } from "../../../src/blocks/assets/index.ts";

import {
  assetsBlock,
  assetsEvents,
  assetsBinding,
  createAssets,
} from "../../../src/blocks/assets/index.ts";
import { money } from "../../../src/commerce/money.ts";

// A unit square, clockwise: writes send it counterclockwise (RFC 7946).
const CLOCKWISE = [
  [0, 0],
  [0, 1],
  [1, 1],
  [1, 0],
  [0, 0],
];

const AT = "2026-10-22T10:00:00Z";

const LOCATION = {
  id: "l1",
  organizationId: "org-1",
  parentId: "l0",
  kind: "building",
  name: "B1",
  code: "B1",
  address: { city: "Amsterdam" },
  latitude: 52.37,
  longitude: 4.89,
  area: { type: "MultiPolygon", coordinates: [] },
  metadata: { floors: 3 },
  archivedAt: null,
  createdAt: AT,
  updatedAt: AT,
};

const BARE_LOCATION = {
  id: "l0",
  organizationId: "org-1",
  parentId: null,
  kind: "site",
  name: "HQ",
  code: null,
  address: null,
  latitude: null,
  longitude: null,
  area: null,
  metadata: null,
  archivedAt: AT,
  createdAt: AT,
  updatedAt: AT,
};

const ASSET = {
  id: "a1",
  organizationId: "org-1",
  locationId: "l1",
  kind: "laptop",
  name: "MBP",
  tag: "TAG-1",
  serialNumber: "SN1",
  status: "active",
  assigneeType: "member",
  assigneeId: "u2",
  latitude: 52.371,
  longitude: 4.891,
  metadata: {},
  retiredAt: null,
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const BARE_ASSET = {
  id: "a2",
  organizationId: "org-1",
  locationId: null,
  kind: "van",
  name: "Van",
  tag: null,
  serialNumber: null,
  status: "retired",
  assigneeType: "party",
  assigneeId: null,
  latitude: 52.1,
  longitude: null,
  metadata: null,
  retiredAt: AT,
  createdBy: null,
  createdAt: AT,
  updatedAt: AT,
};

const ASSIGNMENT = {
  id: "s1",
  assetId: "a1",
  assigneeType: "member",
  assigneeId: "u2",
  note: "for travel",
  assignedBy: "u1",
  assignedAt: AT,
  releasedAt: AT,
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

describe("createAssets", () => {
  it("restores an archived location", async () => {
    const fake = fakeTransport({ restore_asset_location: BARE_LOCATION });
    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect(await assets.restoreLocation("l0").orThrow()).toMatchObject({
      id: BARE_LOCATION.id,
    });
    expect(fake.calls).toEqual([
      ["restore_asset_location", { location_id: "l0" }],
    ]);
  });

  it("creates, reads and lists locations in the block's tenant", async () => {
    const fake = fakeTransport({
      create_asset_location: LOCATION,
      update_asset_location: BARE_LOCATION,
      archive_asset_location: BARE_LOCATION,
      get_asset_location: {
        ...LOCATION,
        path: [{ id: "l0", kind: "site", name: "HQ" }],
        locations: 2,
        assets: 5,
      },
      list_asset_locations: [LOCATION, BARE_LOCATION],
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const created = await assets
      .createLocation({
        kind: "building",
        name: "B1",
        parentId: "l0",
        code: "B1",
        address: { city: "Amsterdam" },
        point: { latitude: 52.37, longitude: 4.89 },
        area: { type: "Polygon", coordinates: [CLOCKWISE] },
        metadata: { floors: 3 },
      })
      .orThrow();

    expect(created).toMatchObject({
      id: "l1",
      parentId: "l0",
      code: "B1",
      point: { latitude: 52.37, longitude: 4.89 },
      area: { type: "MultiPolygon" },
      address: { city: "Amsterdam" },
    });
    expect(created.archivedAt).toBeUndefined();

    const bare = await assets.createLocation({ kind: "site", name: "HQ" });

    expect(bare.ok).toBe(true);

    const updated = await assets
      // SAFETY: an explicit `undefined` exercises the skip branch that
      // `exactOptionalPropertyTypes` rules out for typed callers.
      .updateLocation({
        locationId: "l0",
        patch: {
          name: "Head office",
          point: null,
          code: undefined,
        } as unknown as AssetLocationPatch,
      })
      .orThrow();

    expect(updated).toMatchObject({ address: {}, metadata: {} });
    expect(updated.parentId).toBeUndefined();
    expect(updated.point).toBeUndefined();
    expect(updated.area).toBeUndefined();
    expect(updated.archivedAt?.toString()).toBe(AT);

    await assets
      .updateLocation({
        locationId: "l0",
        patch: { point: { latitude: 1, longitude: 2 } },
      })
      .orThrow();
    await assets.archiveLocation("l0").orThrow();

    const detail = await assets.location("l1").orThrow();

    expect(detail).toMatchObject({
      path: [{ id: "l0", kind: "site", name: "HQ" }],
      locations: 2,
      assets: 5,
    });

    expect(await assets.locations().orThrow()).toHaveLength(2);

    await assets
      .locations({ parentId: "l0", includeArchived: true, pageSize: 10 })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "create_asset_location",
        {
          tenant: "org-1",
          kind: "building",
          name: "B1",
          parent_id: "l0",
          code: "B1",
          address: { city: "Amsterdam" },
          latitude: 52.37,
          longitude: 4.89,
          area: { type: "Polygon", coordinates: [CLOCKWISE.toReversed()] },
          metadata: { floors: 3 },
        },
      ],
      [
        "create_asset_location",
        {
          tenant: "org-1",
          kind: "site",
          name: "HQ",
          parent_id: null,
          code: null,
          address: null,
          latitude: null,
          longitude: null,
          area: null,
          metadata: null,
        },
      ],
      [
        "update_asset_location",
        {
          location_id: "l0",
          patch: { name: "Head office", latitude: null, longitude: null },
        },
      ],
      [
        "update_asset_location",
        { location_id: "l0", patch: { latitude: 1, longitude: 2 } },
      ],
      ["archive_asset_location", { location_id: "l0" }],
      ["get_asset_location", { location_id: "l1" }],
      [
        "list_asset_locations",
        {
          tenant: "org-1",
          parent_id: null,
          include_archived: false,
          page_size: null,
        },
      ],
      [
        "list_asset_locations",
        {
          tenant: "org-1",
          parent_id: "l0",
          include_archived: true,
          page_size: 10,
        },
      ],
    ]);
  });

  it("reads a location's counts as zero when they're missing", async () => {
    const fake = fakeTransport({
      get_asset_location: { ...LOCATION, path: [] },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect(await assets.location("l1").orThrow()).toMatchObject({
      path: [],
      locations: 0,
      assets: 0,
    });
  });

  it("creates, updates, lists and reads assets", async () => {
    const fake = fakeTransport({
      create_asset: ASSET,
      update_asset: BARE_ASSET,
      page_assets: { items: [ASSET, BARE_ASSET], hasMore: false },
      get_asset: {
        ...ASSET,
        locationPath: [{ id: "l1", kind: "building", name: "B1" }],
        links: {
          bookingResources: [{ id: "r1", name: "Room" }],
          tasks: [{ id: "w1", title: "Fix" }],
        },
      },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const created = await assets
      .createAsset({
        kind: "laptop",
        name: "MBP",
        locationId: "l1",
        tag: "TAG-1",
        serialNumber: "SN1",
        point: { latitude: 52.371, longitude: 4.891 },
        metadata: { color: "grey" },
      })
      .orThrow();

    expect(created).toMatchObject({
      assignee: { type: "member", id: "u2" },
      point: { latitude: 52.371, longitude: 4.891 },
      createdBy: "u1",
      status: "active",
    });
    expect(created.retiredAt).toBeUndefined();

    await assets.createAsset({ kind: "van", name: "Van" }).orThrow();

    const retired = await assets
      .updateAsset({ assetId: "a2", patch: { status: "retired" } })
      .orThrow();

    expect(retired.assignee).toBeUndefined();
    expect(retired.point).toBeUndefined();
    expect(retired.locationId).toBeUndefined();
    expect(retired.retiredAt?.toString()).toBe(AT);

    expect((await assets.page().orThrow()).items).toHaveLength(2);

    await assets
      .page({
        q: "mbp",
        filters: { kind: ["laptop"], status: ["active"] },
        limit: 20,
      })
      .orThrow();

    const detail = await assets.asset("a1").orThrow();

    expect(detail).toMatchObject({
      locationPath: [{ id: "l1", kind: "building", name: "B1" }],
      links: {
        bookingResources: [{ id: "r1", name: "Room" }],
        tasks: [{ id: "w1", title: "Fix" }],
      },
    });

    expect(fake.calls).toEqual([
      [
        "create_asset",
        {
          tenant: "org-1",
          kind: "laptop",
          name: "MBP",
          location_id: "l1",
          tag: "TAG-1",
          serial_number: "SN1",
          latitude: 52.371,
          longitude: 4.891,
          metadata: { color: "grey" },
        },
      ],
      [
        "create_asset",
        {
          tenant: "org-1",
          kind: "van",
          name: "Van",
          location_id: null,
          tag: null,
          serial_number: null,
          latitude: null,
          longitude: null,
          metadata: null,
        },
      ],
      ["update_asset", { asset_id: "a2", patch: { status: "retired" } }],
      ["page_assets", { tenant: "org-1", filters: { paged: true } }],
      [
        "page_assets",
        {
          tenant: "org-1",
          filters: {
            kind: ["laptop"],
            status: ["active"],
            search: "mbp",
            limit: 20,
            paged: true,
          },
        },
      ],
      ["get_asset", { asset_id: "a1" }],
    ]);
  });

  it("reads an asset without links as empty lists", async () => {
    const fake = fakeTransport({
      get_asset: { ...ASSET, locationPath: [], links: null },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect(await assets.asset("a1").orThrow()).toMatchObject({
      links: { bookingResources: [], tasks: [] },
    });
  });

  it("lends an asset, reads the acknowledgement and the ownership history", async () => {
    const period = {
      id: "o1",
      assetId: "a1",
      ownerType: "customer",
      ownerId: "c1",
      ownership: "customer",
      note: "Sold",
      changedBy: "u1",
      startedAt: AT,
      endedAt: null,
    };

    const fake = fakeTransport({
      assign_asset: ASSET,
      release_asset: BARE_ASSET,
      acknowledge_asset_assignment: {
        ...ASSIGNMENT,
        releasedAt: null,
        expectedReturnOn: "2026-12-24",
        conditionOut: "Clean",
        acknowledgedAt: AT,
      },
      asset_ownership_history: [
        period,
        {
          ...period,
          id: "o0",
          ownerType: null,
          ownerId: null,
          ownership: "stock",
          endedAt: AT,
        },
      ],
      assets_owned_by: [{ ...ASSET, period }],
    });

    const assets = createAssets({ transport: fake.transport });

    await assets
      .assign({
        assetId: "a1",
        assignee: { type: "member", id: "u2" },
        expectedReturnOn: Temporal.PlainDate.from("2026-12-24"),
        conditionOut: "Clean",
      })
      .orThrow();
    const acknowledged = await assets.acknowledge("a1").orThrow();
    await assets.release({ assetId: "a1", conditionIn: "Scratched" }).orThrow();
    const history = await assets.ownershipHistory({ assetId: "a1" }).orThrow();

    const owned = await assets
      .ownedBy({ owner: { id: "c1" }, at: Temporal.Instant.from(AT) })
      .orThrow();

    expect(acknowledged).toMatchObject({ conditionOut: "Clean" });
    expect(acknowledged.acknowledgedAt).toBeDefined();
    expect(history[0]).toMatchObject({
      owner: { type: "customer", id: "c1" },
      ownership: "customer",
      note: "Sold",
    });
    expect(history[1]?.owner).toBeUndefined();
    expect(owned[0]?.period.owner).toEqual({ type: "customer", id: "c1" });
    expect(fake.calls.map(([fn, args]) => [fn, args])).toEqual([
      [
        "assign_asset",
        {
          asset_id: "a1",
          assignee_type: "member",
          assignee_id: "u2",
          note: null,
          expected_return_on: "2026-12-24",
          condition_out: "Clean",
        },
      ],
      ["acknowledge_asset_assignment", { asset_id: "a1" }],
      ["release_asset", { asset_id: "a1", condition_in: "Scratched" }],
      ["asset_ownership_history", { asset_id: "a1", page_size: null }],
      [
        "assets_owned_by",
        { owner_id: "c1", owner_type: null, at: AT, page_size: null },
      ],
    ]);
  });

  it("transfers, merges and reparents assets", async () => {
    const fake = fakeTransport({
      transfer_asset: ASSET,
      merge_assets: ASSET,
      set_asset_parent: BARE_ASSET,
    });

    const assets = createAssets({ transport: fake.transport });

    await assets
      .transfer({
        assetId: "a1",
        ownership: "customer",
        owner: { type: "customer", id: "c1" },
        note: "Sold",
        effectiveAt: Temporal.Instant.from(AT),
      })
      .orThrow();
    await assets.transfer({ assetId: "a1", ownership: "stock" }).orThrow();

    const kept = await assets.merge({ keepId: "a1", dropId: "a2" }).orThrow();

    const moved = await assets
      .setParent({ assetId: "a2", parentId: null })
      .orThrow();

    expect(kept.id).toBe("a1");
    expect(moved.id).toBe("a2");
    expect(fake.calls).toEqual([
      [
        "transfer_asset",
        {
          asset_id: "a1",
          ownership: "customer",
          owner_type: "customer",
          owner_id: "c1",
          note: "Sold",
          effective_at: AT,
        },
      ],
      [
        "transfer_asset",
        {
          asset_id: "a1",
          ownership: "stock",
          owner_type: null,
          owner_id: null,
          note: null,
          effective_at: null,
        },
      ],
      ["merge_assets", { keep_id: "a1", drop_id: "a2" }],
      ["set_asset_parent", { asset_id: "a2", parent_id: null }],
    ]);
  });

  it("reads a status the app added", async () => {
    const pending = fakeTransport({
      get_asset: { ...ASSET, status: "pending" },
    });

    expect(
      await createAssets({ transport: pending.transport })
        .asset("a1")
        .orThrow(),
    ).toMatchObject({ status: "pending" });
  });

  it("assigns, releases and lists an asset's assignments", async () => {
    const fake = fakeTransport({
      assign_asset: ASSET,
      release_asset: BARE_ASSET,
      list_assets: [ASSET],
      asset_assignment_history: [
        ASSIGNMENT,
        { ...ASSIGNMENT, note: null, assignedBy: null, releasedAt: null },
      ],
    });

    const assets = createAssets({ transport: fake.transport });

    await assets
      .assign({
        assetId: "a1",
        assignee: { type: "member", id: "u2" },
        note: "for travel",
      })
      .orThrow();
    await assets
      .assign({ assetId: "a1", assignee: { type: "party", id: "p1" } })
      .orThrow();
    await assets.release("a1").orThrow();
    await assets
      .assignedTo({ assignee: { type: "parties", id: "p1" } })
      .orThrow();
    await assets
      .assignedTo({ assignee: { type: "member", id: "u2" }, pageSize: 5 })
      .orThrow();

    const history = await assets.assignments({ assetId: "a1" }).orThrow();

    expect(history[0]).toMatchObject({
      assignee: { type: "member", id: "u2" },
      note: "for travel",
      assignedBy: "u1",
    });
    expect(history[1]?.note).toBeUndefined();
    expect(history[1]?.releasedAt).toBeUndefined();

    await assets.assignments({ assetId: "a1", pageSize: 3 }).orThrow();

    expect(fake.calls.map(([fn, args]) => [fn, args])).toEqual([
      [
        "assign_asset",
        {
          asset_id: "a1",
          assignee_type: "member",
          assignee_id: "u2",
          note: "for travel",
        },
      ],
      [
        "assign_asset",
        {
          asset_id: "a1",
          assignee_type: "party",
          assignee_id: "p1",
          note: null,
        },
      ],
      ["release_asset", { asset_id: "a1" }],
      [
        "list_assets",
        expect.objectContaining({
          tenant: null,
          assignee_type: "parties",
          assignee_id: "p1",
          page_size: null,
        }),
      ],
      [
        "list_assets",
        expect.objectContaining({
          tenant: null,
          assignee_type: "member",
          assignee_id: "u2",
          page_size: 5,
        }),
      ],
      ["asset_assignment_history", { asset_id: "a1", page_size: null }],
      ["asset_assignment_history", { asset_id: "a1", page_size: 3 }],
    ]);
  });

  it("refuses a point or an area that is not valid GeoJSON", async () => {
    const fake = fakeTransport({});
    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const hint = async (
      result: PromiseLike<
        { ok: true } | { ok: false; error: { hint?: string } }
      >,
    ) => {
      const settled = await result;

      return settled.ok ? undefined : settled.error.hint;
    };

    expect(
      await hint(
        assets.createLocation({
          kind: "site",
          name: "Open ring",
          area: { type: "Polygon", coordinates: [CLOCKWISE.slice(0, 4)] },
        }),
      ),
    ).toBe("ASSETS_GEOMETRY_INVALID");
    expect(
      await hint(
        assets.createAsset({
          kind: "van",
          name: "Van 1",
          point: { latitude: 95, longitude: 4 },
        }),
      ),
    ).toBe("ASSETS_GEOMETRY_INVALID");
    expect(
      await hint(
        assets.updateLocation({
          locationId: "l1",
          patch: { area: { type: "Point", coordinates: [0, 0] } },
        }),
      ),
    ).toBe("ASSETS_GEOMETRY_INVALID");
    expect(fake.calls).toEqual([]);
  });

  it("finds assets and locations near a point and inside areas", async () => {
    const fake = fakeTransport({
      assets_near: {
        assets: [{ ...ASSET, distanceMeters: 130.5 }],
        locations: [{ ...LOCATION }],
      },
      asset_locations_at: [LOCATION],
      set_asset_link: null,
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const near = await assets
      .near({ latitude: 52.37, longitude: 4.89, radiusMeters: 1000 })
      .orThrow();

    expect(near.assets[0]?.distanceMeters).toBe(130.5);
    expect(near.locations[0]?.distanceMeters).toBe(0);

    await assets
      .near({
        latitude: 52.37,
        longitude: 4.89,
        radiusMeters: 50,
        kind: "laptop",
        pageSize: 5,
      })
      .orThrow();

    expect(
      await assets.locationsAt({ latitude: 52.37, longitude: 4.89 }).orThrow(),
    ).toHaveLength(1);

    expect(
      await assets
        .link({ target: { type: "task", id: "w1" }, assetId: "a1" })
        .orThrow(),
    ).toEqual({ type: "task", id: "w1", assetId: "a1" });

    await assets
      .link({ target: { type: "booking_resource", id: "r1" }, assetId: null })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "assets_near",
        {
          tenant: "org-1",
          latitude: 52.37,
          longitude: 4.89,
          radius_meters: 1000,
          kind: null,
          page_size: null,
        },
      ],
      [
        "assets_near",
        {
          tenant: "org-1",
          latitude: 52.37,
          longitude: 4.89,
          radius_meters: 50,
          kind: "laptop",
          page_size: 5,
        },
      ],
      [
        "asset_locations_at",
        { tenant: "org-1", latitude: 52.37, longitude: 4.89 },
      ],
      [
        "set_asset_link",
        { target_type: "task", target_id: "w1", asset_id: "a1" },
      ],
      [
        "set_asset_link",
        { target_type: "booking_resource", target_id: "r1", asset_id: null },
      ],
    ]);
  });

  it("fails tenant-scoped calls without a tenant", async () => {
    const fake = fakeTransport({});
    const assets = createAssets({ transport: fake.transport });

    expect((await assets.page()).ok).toBe(false);
    expect((await assets.locations()).ok).toBe(false);
    expect(
      (await assets.near({ latitude: 0, longitude: 0, radiusMeters: 1 })).ok,
    ).toBe(false);
    expect(fake.calls).toEqual([]);
  });
});

describe("assetsBinding", () => {
  it("loads the assets a record holds", async () => {
    const fake = fakeTransport({ list_assets: [ASSET] });
    const assets = createAssets({ transport: fake.transport });

    const rows = await assetsBinding
      .get(assets, { type: "parties", id: "p1" }, undefined)
      .orThrow();

    expect(rows).toHaveLength(1);
    expect(fake.calls[0]?.[1]).toMatchObject({
      assignee_type: "parties",
      assignee_id: "p1",
    });
  });

  it("is the block's record binding and listens to asset events", () => {
    expect(assetsBlock.record).toBe(assetsBinding);
    expect(assetsBinding.events).toEqual(["asset.*"]);
    expect(assetsEvents.types).toContain("asset.assigned");
  });
});

describe("asset book values", () => {
  const BOOKED = {
    ...ASSET,
    currency: "EUR",
    acquisitionCost: "12000",
    acquiredOn: "2026-01-15",
    usefulLifeMonths: 12,
    residualValue: "0",
    depreciationMethod: "straight_line",
    depreciationRateBps: null,
    disposedOn: null,
    disposalAmount: null,
  };

  const MONTH = {
    id: "d1",
    organizationId: "org-1",
    assetId: "a1",
    periodStart: "2026-01-01",
    amount: "1000",
    currency: "EUR",
    entryId: "e1",
    createdAt: AT,
  };

  it("sends the book value fields as minor units and reads them back", async () => {
    const fake = fakeTransport({ update_asset: BOOKED });
    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const asset = await assets
      .updateAsset({
        assetId: "a1",
        patch: {
          acquisitionCost: money(12_000n, "EUR"),
          acquiredOn: Temporal.PlainDate.from("2026-01-15"),
          usefulLifeMonths: 12,
          residualValue: null,
          depreciationMethod: "straight_line",
        },
      })
      .orThrow();

    expect(fake.calls[0]?.[1]).toEqual({
      asset_id: "a1",
      patch: {
        acquisitionCost: "12000",
        currency: "EUR",
        acquiredOn: "2026-01-15",
        usefulLifeMonths: 12,
        residualValue: null,
        depreciationMethod: "straight_line",
      },
    });
    expect(asset).toMatchObject({
      acquisitionCost: money(12_000n, "EUR"),
      residualValue: money(0n, "EUR"),
      usefulLifeMonths: 12,
      depreciationMethod: "straight_line",
    });
    expect(asset.acquiredOn?.toString()).toBe("2026-01-15");
    expect(asset.disposedOn).toBeUndefined();
  });

  it("refuses a residual value in another currency than the cost", async () => {
    const fake = fakeTransport({});
    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const result = await assets.updateAsset({
      assetId: "a1",
      patch: {
        acquisitionCost: money(12_000n, "EUR"),
        residualValue: money(100n, "USD"),
      },
    });

    expect(result.ok ? undefined : result.error.hint).toBe("CURRENCY_MISMATCH");
    expect(fake.calls).toEqual([]);
  });

  it("lists the booked months and disposes of an asset", async () => {
    const fake = fakeTransport({
      list_asset_depreciations: [MONTH, { ...MONTH, id: "d2", entryId: null }],
      dispose_asset: {
        ...BOOKED,
        status: "retired",
        disposedOn: "2026-05-10",
        disposalAmount: "9000",
        accumulatedDepreciation: "4000",
        bookValue: "8000",
        locationPath: [],
        links: {},
      },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const months = await assets.depreciations({ assetId: "a1" }).orThrow();

    expect(months[0]).toMatchObject({
      id: "d1",
      amount: money(1000n, "EUR"),
      entryId: "e1",
    });
    expect(months[0]?.periodStart.toString()).toBe("2026-01-01");
    expect(months[1]?.entryId).toBeUndefined();

    const disposed = await assets
      .dispose({
        assetId: "a1",
        disposal: {
          on: Temporal.PlainDate.from("2026-05-10"),
          proceeds: money(9000n, "EUR"),
        },
      })
      .orThrow();

    expect(disposed).toMatchObject({
      status: "retired",
      disposalAmount: money(9000n, "EUR"),
      accumulatedDepreciation: money(4000n, "EUR"),
      bookValue: money(8000n, "EUR"),
    });
    expect(disposed.disposedOn?.toString()).toBe("2026-05-10");

    await assets
      .dispose({
        assetId: "a1",
        disposal: { on: Temporal.PlainDate.from("2026-05-10") },
      })
      .orThrow();

    expect(fake.calls.slice(1)).toEqual([
      [
        "dispose_asset",
        {
          asset_id: "a1",
          disposed_on: "2026-05-10",
          amount: "9000",
          currency: "EUR",
        },
      ],
      [
        "dispose_asset",
        {
          asset_id: "a1",
          disposed_on: "2026-05-10",
          amount: "0",
          currency: null,
        },
      ],
    ]);
  });

  it("runs depreciation for one organization or all of them", async () => {
    const fake = fakeTransport({
      run_asset_depreciation: { until: "2026-03-31", assets: 2, months: 5 },
    });

    const assets = createAssets({ transport: fake.transport });

    const run = await assets
      .runDepreciation({
        organizationId: "org-1",
        until: Temporal.PlainDate.from("2026-03-31"),
      })
      .orThrow();

    expect(run).toMatchObject({ assets: 2, months: 5 });
    expect(run.until.toString()).toBe("2026-03-31");

    await assets.runDepreciation().orThrow();

    expect(fake.calls.map(([, args]) => args)).toEqual([
      { tenant: "org-1", until: "2026-03-31" },
      { tenant: null, until: null },
    ]);
  });

  it("reads an asset without a currency or a method", async () => {
    const fake = fakeTransport({
      get_asset: {
        ...ASSET,
        currency: null,
        depreciationMethod: "none",
        acquisitionCost: null,
        locationPath: [],
        links: {},
      },
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    const asset = await assets.asset("a1").orThrow();

    expect(asset.depreciationMethod).toBe("none");
    expect(asset.acquisitionCost).toBeUndefined();
    expect(asset.bookValue).toBeUndefined();
  });

  it("fails a month without an amount", async () => {
    const fake = fakeTransport({
      list_asset_depreciations: [{ ...MONTH, amount: null }],
    });

    const assets = createAssets({ transport: fake.transport, tenant: "org-1" });

    expect((await assets.depreciations({ assetId: "a1" })).ok).toBe(false);
  });
});
