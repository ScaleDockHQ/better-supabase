import type { Money } from "../../commerce/money.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { AssetVehicles } from "./vehicles.ts";

import { optionalPlainDateOf, plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import {
  checkGeoArea,
  checkGeoPoint,
  orientGeoArea,
} from "../../core/geojson.ts";
import { AsyncResult } from "../../core/result.ts";
import { amountsError, amountText, optionalMoneyOf } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { assetListSurface } from "./lists.ts";
import { ownerAt } from "./vehicle-registry.ts";
import { vehicleClient } from "./vehicles.ts";

export interface AssetsOptions
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Assets>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** A point in WGS 84 degrees. */
export interface GeoPoint {
  readonly latitude: number;
  readonly longitude: number;
}

/**
 * A GeoJSON Polygon or MultiPolygon (RFC 7946), for a location's area. Writes
 * check it and turn exterior rings counterclockwise and holes clockwise.
 */
export type GeoArea = Readonly<Record<string, unknown>>;

/** A place in the hierarchy: a site, building, floor, unit or room. */
export interface AssetLocation {
  readonly id: string;
  readonly organizationId: string;
  readonly parentId?: string;
  readonly kind: string;
  readonly name: string;
  /** Unique in the organization. */
  readonly code?: string;
  readonly address: Readonly<Record<string, unknown>>;
  readonly point?: GeoPoint;
  /** The outline as GeoJSON, with the `postgis` option. */
  readonly area?: GeoArea;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly archivedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** One step of a location's path from the top. */
export interface AssetLocationStep {
  readonly id: string;
  readonly kind: string;
  readonly name: string;
}

export interface AssetLocationDetail extends AssetLocation {
  /** From the top down to this location. */
  readonly path: readonly AssetLocationStep[];
  /** Open sublocations. */
  readonly locations: number;
  /** Assets in service at this location. */
  readonly assets: number;
}

export interface AssetLocationInput {
  readonly kind: string;
  readonly name: string;
  readonly parentId?: string;
  readonly code?: string;
  readonly address?: Readonly<Record<string, unknown>>;
  readonly point?: GeoPoint;
  /** Needs the `postgis` option. */
  readonly area?: GeoArea;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** What to change; `null` clears an optional field. */
export interface AssetLocationPatch {
  readonly kind?: string;
  readonly name?: string;
  readonly parentId?: string | null;
  readonly code?: string | null;
  readonly address?: Readonly<Record<string, unknown>> | null;
  readonly point?: GeoPoint | null;
  readonly area?: GeoArea | null;
  readonly metadata?: Readonly<Record<string, unknown>> | null;
}

/**
 * `active`, `maintenance` or `retired`, or a status the app adds through
 * `blocks.assets.options.statuses` or its own table, such as `pending`. Only
 * `retired` ends an asset's service.
 */
export type AssetStatus =
  | "active"
  | "maintenance"
  | "retired"
  | (string & Record<never, never>);

/**
 * `straight_line` spreads the cost less the residual value over the useful
 * life; `declining_balance` takes a yearly rate of the book value.
 */
export type DepreciationMethod = "none" | "straight_line" | "declining_balance";

/**
 * Who an asset belongs to. `stock` has no owner; `trade_in` came in as part of
 * a sale.
 */
export type AssetOwnership =
  | "customer"
  | "stock"
  | "trade_in"
  | "loan"
  | "rental";

/** Who or what holds an asset: `member` (a user id) or a record. */
export interface AssetAssignee {
  readonly type: string;
  readonly id: string;
}

export interface Asset {
  readonly id: string;
  readonly organizationId: string;
  readonly locationId?: string;
  /** The asset this one is part of or fitted to. */
  readonly parentId?: string;
  /** Absent when the assets table has no ownership column. */
  readonly ownership?: AssetOwnership;
  /** The owner's id, with `blocks.assets.options.owner`. */
  readonly ownerId?: string;
  /** Empty when the assets table has no kind column. */
  readonly kind: string;
  readonly name: string;
  /** The asset tag, unique in the organization. */
  readonly tag?: string;
  readonly serialNumber?: string;
  readonly status: AssetStatus;
  readonly assignee?: AssetAssignee;
  /** Where a moving asset was last seen. */
  readonly point?: GeoPoint;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly retiredAt?: Temporal.Instant;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** What the asset cost; with `currency` the amounts below share it. */
  readonly acquisitionCost?: Money;
  readonly acquiredOn?: Temporal.PlainDate;
  readonly usefulLifeMonths?: number;
  /** What the asset is worth at the end of its useful life. */
  readonly residualValue?: Money;
  /** Absent when the assets table has no depreciation columns. */
  readonly depreciationMethod?: DepreciationMethod;
  /** Declining balance: the yearly rate in basis points (2000 is 20%). */
  readonly depreciationRateBps?: number;
  readonly disposedOn?: Temporal.PlainDate;
  /** What the disposal brought in. */
  readonly disposalAmount?: Money;
}

/** The records that name an asset, when their blocks are installed. */
export interface AssetLinks {
  readonly bookingResources: readonly {
    readonly id: string;
    readonly name: string;
  }[];
  /** Open work items, newest first, at most 50. */
  readonly tasks: readonly { readonly id: string; readonly title: string }[];
  /** Order, invoice and quote lines that name the asset, at most 50 each. */
  readonly orderLines: readonly AssetLineRef[];
  readonly invoiceLines: readonly AssetLineRef[];
  readonly quoteLines: readonly AssetLineRef[];
}

/** A sales line that names an asset, with the order, invoice or quote it is on. */
export interface AssetLineRef {
  readonly id: string;
  readonly documentId: string;
}

export interface AssetDetail extends Asset {
  readonly locationPath: readonly AssetLocationStep[];
  readonly links: AssetLinks;
  /** The assets fitted to this one, by name. Empty without a parent column. */
  readonly parts: readonly Asset[];
  /** The depreciation booked so far, with an acquisition cost. */
  readonly accumulatedDepreciation?: Money;
  /** The acquisition cost less the depreciation booked. */
  readonly bookValue?: Money;
}

/** One month of an asset's depreciation. */
export interface AssetDepreciation {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId: string;
  /** The first day of the month. */
  readonly periodStart: Temporal.PlainDate;
  readonly amount: Money;
  /** The accounting entry, when accounting books it. */
  readonly entryId?: string;
  readonly createdAt: Temporal.Instant;
}

/** What a depreciation run booked. */
export interface AssetDepreciationRun {
  readonly until: Temporal.PlainDate;
  /** The assets that booked at least one month. */
  readonly assets: number;
  /** The months booked. */
  readonly months: number;
}

export interface AssetInput {
  /** Leave it out when the assets table has no kind column. */
  readonly kind?: string;
  readonly name: string;
  readonly locationId?: string;
  readonly tag?: string;
  readonly serialNumber?: string;
  readonly point?: GeoPoint;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** What to change; `null` clears an optional field. Retiring releases it. */
export interface AssetPatch {
  readonly kind?: string;
  readonly name?: string;
  readonly locationId?: string | null;
  readonly tag?: string | null;
  readonly serialNumber?: string | null;
  readonly status?: AssetStatus;
  readonly point?: GeoPoint | null;
  readonly metadata?: Readonly<Record<string, unknown>> | null;
  /**
   * The book value fields. The cost, its currency and the acquisition date are
   * fixed once a month has depreciated, and none of them change after a
   * disposal.
   */
  readonly acquisitionCost?: Money | null;
  readonly acquiredOn?: Temporal.PlainDate | null;
  readonly usefulLifeMonths?: number | null;
  /** In the cost's currency. */
  readonly residualValue?: Money | null;
  readonly depreciationMethod?: DepreciationMethod;
  readonly depreciationRateBps?: number | null;
}

export interface AssetListOptions {
  readonly locationId?: string;
  /** With `locationId`, also the assets below it. */
  readonly includeSublocations?: boolean;
  readonly kind?: string;
  readonly status?: AssetStatus;
  readonly assignee?: AssetAssignee;
  /** Part of the name, or an exact tag or serial number. */
  readonly query?: string;
  /** Pages back from an asset's `createdAt`. */
  readonly before?: Temporal.Instant;
  /**
   * The previous page's last id, with `before`, so rows that share its time are
   * neither skipped nor repeated.
   */
  readonly beforeId?: string;
  readonly pageSize?: number;
}

export interface AssetAssignment {
  readonly id: string;
  readonly assetId: string;
  readonly assignee: AssetAssignee;
  readonly note?: string;
  /** What the holder held the asset as, for an assignment made by `transfer`. */
  readonly ownership?: AssetOwnership;
  readonly assignedBy?: string;
  readonly assignedAt: Temporal.Instant;
  readonly releasedAt?: Temporal.Instant;
  /** When a lent asset is due back. */
  readonly expectedReturnOn?: Temporal.PlainDate;
  /** The condition the asset left in. */
  readonly conditionOut?: string;
  /** The condition the asset came back in. */
  readonly conditionIn?: string;
  /** When the holder confirmed they received the asset. */
  readonly acknowledgedAt?: Temporal.Instant;
}

/**
 * One period of an asset's ownership: who owned it, as what, from when until
 * when (open while `endedAt` is absent), and who recorded the change.
 */
export interface AssetOwnershipPeriod {
  readonly id: string;
  readonly assetId: string;
  /** Absent for stock and other periods without an owner. */
  readonly owner?: AssetAssignee;
  readonly ownership?: AssetOwnership;
  /**
   * The owner's name when the period opened, with `owner.name` or as recorded;
   * it stays after the owner is deleted.
   */
  readonly ownerName?: string;
  readonly note?: string;
  readonly changedBy?: string;
  readonly startedAt: Temporal.Instant;
  readonly endedAt?: Temporal.Instant;
}

export interface AssetsNearOptions extends GeoPoint {
  /** Above 0, at most 1,000,000. */
  readonly radiusMeters: number;
  readonly kind?: string;
  readonly pageSize?: number;
}

/** What is near a point, nearest first. */
export interface AssetsNear {
  readonly assets: readonly (Asset & { readonly distanceMeters: number })[];
  readonly locations: readonly (AssetLocation & {
    readonly distanceMeters: number;
  })[];
}

/** A record that can name an asset. */
export interface AssetLinkTarget {
  readonly type:
    | "booking_resource"
    | "task"
    | "order_line"
    | "invoice_line"
    | "quote_line";
  readonly id: string;
}

export interface Assets extends AssetVehicles {
  /** Needs `assets.manage`. */
  createLocation(input: AssetLocationInput): AsyncResult<AssetLocation>;
  updateLocation(input: {
    locationId: string;
    patch: AssetLocationPatch;
  }): AsyncResult<AssetLocation>;
  /** Only a location without open sublocations or assets in service. */
  archiveLocation(locationId: string): AsyncResult<AssetLocation>;
  /** Brings an archived location back; its parent must be active. */
  restoreLocation(locationId: string): AsyncResult<AssetLocation>;
  location(locationId: string): AsyncResult<AssetLocationDetail>;
  /** The locations under `parentId`, or the top ones. */
  locations(options?: {
    readonly parentId?: string;
    readonly includeArchived?: boolean;
    readonly pageSize?: number;
  }): AsyncResult<readonly AssetLocation[]>;
  /** Needs `assets.manage`. */
  createAsset(input: AssetInput): AsyncResult<Asset>;
  updateAsset(input: {
    assetId: string;
    patch: AssetPatch;
  }): AsyncResult<Asset>;
  asset(assetId: string): AsyncResult<AssetDetail>;
  /**
   * One keyset page of the block tenant's assets the caller can read, newest
   * first. Sort by `createdAt` or `name`; filter by `kind`, `status`,
   * `assigneeType`, `assigneeId`, `locationId` and `includeSublocations`; `q`
   * searches the name, tag and serial number.
   */
  page(options?: PageOptions): AsyncResult<ListPage<Asset>>;
  /** The values of each facet (`status`, `kind`) and how many assets hold each. */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many assets match the page's filters. */
  count(options?: CountOptions): AsyncResult<Count>;
  /** The assets a member or a record holds. The record decides the tenant. */
  assignedTo(
    input: { assignee: RecordRef | AssetAssignee } & {
      readonly pageSize?: number;
    },
  ): AsyncResult<readonly Asset[]>;
  /**
   * Needs `assets.assign`. Ends the previous assignment. A loan of equipment
   * records `expectedReturnOn` and the condition it left in.
   */
  assign(
    input: { assetId: string; assignee: AssetAssignee } & {
      readonly note?: string;
      readonly expectedReturnOn?: Temporal.PlainDate;
      readonly conditionOut?: string;
    },
  ): AsyncResult<Asset>;
  /** Ends the assignment; `conditionIn` records the condition it came back in. */
  release(
    input: string | { readonly assetId: string; readonly conditionIn?: string },
  ): AsyncResult<Asset>;
  /**
   * The holder confirms they received the asset. The member who holds it, or a
   * member with `assets.assign`, can acknowledge it; a second call changes
   * nothing.
   */
  acknowledge(assetId: string): AsyncResult<AssetAssignment>;
  /**
   * The asset's ownership periods, newest first. With
   * `blocks.assets.options.owner` they come from `asset_ownerships`, else from
   * the assignments `transfer` opened.
   */
  ownershipHistory(
    input: { assetId: string } & { readonly pageSize?: number },
  ): AsyncResult<readonly AssetOwnershipPeriod[]>;
  /**
   * Who owned the asset at `at`: the owner of the ownership period that was
   * running then, or `undefined` for stock and for a date before the first
   * period. Reads the whole history, up to 500 periods.
   */
  ownerAt(input: {
    assetId: string;
    at: Temporal.Instant;
  }): AsyncResult<AssetAssignee | undefined>;
  /**
   * The assets an owner owned at `at` (default now), each with its ownership
   * period. Without the typed owner, `owner.type` is required.
   */
  ownedBy(input: {
    owner: { readonly id: string; readonly type?: string };
    at?: Temporal.Instant;
    pageSize?: number;
  }): AsyncResult<
    readonly (Asset & { readonly period: AssetOwnershipPeriod })[]
  >;
  /**
   * Needs `assets.assign`. Moves the asset to a new owner in one step: sets
   * `ownership`, ends the current assignment and, with an `owner`, opens one
   * that records the ownership, so `assignments` reads as the owner history.
   * `stock` takes no owner. `effectiveAt` dates the change in the past, such as
   * a sale registered a week late; it can't precede the current owner's start.
   */
  transfer(input: {
    assetId: string;
    ownership: AssetOwnership;
    owner?: AssetAssignee;
    note?: string;
    effectiveAt?: Temporal.Instant;
  }): AsyncResult<Asset>;
  /**
   * Needs `assets.assign` and `blocks.assets.options.owner`. Records a past
   * ownership period, such as a former owner from before the asset was in the
   * app. `endedAt` is no later than now, and a period that overlaps another of
   * the asset fails with `ASSETS_OWNERSHIP_OVERLAP`. The current owner doesn't
   * change. `ownerName` defaults to the owner's name through `owner.name`.
   */
  recordOwnershipPeriod(input: {
    assetId: string;
    ownership: AssetOwnership;
    startedAt: Temporal.Instant;
    endedAt: Temporal.Instant;
    ownerId?: string;
    ownerName?: string;
    note?: string;
  }): AsyncResult<AssetOwnershipPeriod>;
  /**
   * Needs `assets.manage`. Folds the duplicate `dropId` into `keepId`: every
   * row that points at the duplicate through a foreign key moves, the app's own
   * tables included, and the duplicate is deleted. A unique clash, such as the
   * same identifier on both, fails with `ASSETS_MERGE_CONFLICT`.
   */
  merge(input: { keepId: string; dropId: string }): AsyncResult<Asset>;
  /**
   * Needs `assets.manage`. Fits the asset to `parentId` (a loader to a
   * tractor), or with `null` takes it off.
   */
  setParent(input: {
    assetId: string;
    parentId: string | null;
  }): AsyncResult<Asset>;
  assignments(
    input: { assetId: string } & { readonly pageSize?: number },
  ): AsyncResult<readonly AssetAssignment[]>;
  /** Assets and locations within a radius, in the block's tenant. */
  near(options: AssetsNearOptions): AsyncResult<AssetsNear>;
  /** Locations whose area contains a point. Needs the `postgis` option. */
  locationsAt(point: GeoPoint): AsyncResult<readonly AssetLocation[]>;
  /** Names (or with `null`, clears) the asset a record is about. */
  link(input: {
    target: AssetLinkTarget;
    assetId: string | null;
  }): AsyncResult<AssetLinkTarget & { readonly assetId: string | null }>;
  /** The months an asset has depreciated, oldest first. */
  depreciations(
    input: { assetId: string } & { readonly pageSize?: number },
  ): AsyncResult<readonly AssetDepreciation[]>;
  /**
   * Needs `assets.manage`. Books depreciation through the month before `on`,
   * retires the asset and books the disposal; the proceeds less the book value
   * are a gain or a loss.
   */
  dispose(input: {
    assetId: string;
    disposal: { readonly on: Temporal.PlainDate; readonly proceeds?: Money };
  }): AsyncResult<AssetDetail>;
  /**
   * Service role only. Books every month that ended on or before `until`
   * (default today) for the assets in service, in one organization or in all of
   * them. Each month books once, so run it from a monthly job.
   */
  runDepreciation(options?: {
    readonly organizationId?: string;
    readonly until?: Temporal.PlainDate;
  }): AsyncResult<AssetDepreciationRun>;
}

const OWNERSHIPS: readonly AssetOwnership[] = [
  "customer",
  "stock",
  "trade_in",
  "loan",
  "rental",
];

const ownershipOf = (value: unknown): AssetOwnership | undefined =>
  value === null || value === undefined
    ? undefined
    : enumOrThrow(value, OWNERSHIPS, "asset ownership");

const lineRefsOf = (value: unknown, fn: string): readonly AssetLineRef[] =>
  recordsOf(value ?? [], fn).map((link) => ({
    id: textOf(link["id"]),
    documentId: textOf(link["documentId"]),
  }));

const METHODS: readonly DepreciationMethod[] = [
  "none",
  "straight_line",
  "declining_balance",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

const numberOf = (value: unknown): number | undefined =>
  typeof value === "number" ? value : undefined;

function pointOf(row: Readonly<Record<string, unknown>>): GeoPoint | undefined {
  const latitude = numberOf(row["latitude"]);
  const longitude = numberOf(row["longitude"]);

  return latitude === undefined || longitude === undefined
    ? undefined
    : { latitude, longitude };
}

function stepsOf(value: unknown, fn: string): readonly AssetLocationStep[] {
  return recordsOf(value, fn).map((step) => ({
    id: textOf(step["id"]),
    kind: textOf(step["kind"]),
    name: textOf(step["name"]),
  }));
}

function locationOf(value: unknown, fn: string): AssetLocation {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    kind: textOf(row["kind"]),
    name: textOf(row["name"]),
    address: objectOf(row["address"]),
    metadata: objectOf(row["metadata"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("parentId", optionalText(row["parentId"])),
    ...optional("code", optionalText(row["code"])),
    ...optional("point", pointOf(row)),
    ...optional("area", isRecord(row["area"]) ? row["area"] : undefined),
    ...optional("archivedAt", optionalInstant(row["archivedAt"])),
  };
}

function assetOf(value: unknown, fn: string): Asset {
  const row = recordOf(value, fn);
  const assigneeType = optionalText(row["assigneeType"]);
  const assigneeId = optionalText(row["assigneeId"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    kind: optionalText(row["kind"]) ?? "",
    name: textOf(row["name"]),
    status: textOf(row["status"]),
    metadata: objectOf(row["metadata"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional(
      "assignee",
      assigneeType === undefined || assigneeId === undefined
        ? undefined
        : { type: assigneeType, id: assigneeId },
    ),
    ...optional("locationId", optionalText(row["locationId"])),
    ...optional("parentId", optionalText(row["parentId"])),
    ...optional("ownership", ownershipOf(row["ownership"])),
    ...optional("ownerId", optionalText(row["ownerId"])),
    ...optional("tag", optionalText(row["tag"])),
    ...optional("serialNumber", optionalText(row["serialNumber"])),
    ...optional("point", pointOf(row)),
    ...optional("retiredAt", optionalInstant(row["retiredAt"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
    ...bookOf(row),
  };
}

/** An asset row's book value fields, when the table has them. */
function bookOf(row: Readonly<Record<string, unknown>>): Partial<Asset> {
  if (row["depreciationMethod"] === undefined) {
    return {};
  }

  const currency = optionalText(row["currency"]);

  const amount = (key: string): Money | undefined =>
    currency === undefined
      ? undefined
      : optionalMoneyOf(row[key], currency, key);

  return {
    depreciationMethod: enumOrThrow(
      row["depreciationMethod"],
      METHODS,
      "depreciation method",
    ),
    ...optional("acquisitionCost", amount("acquisitionCost")),
    ...optional("acquiredOn", optionalPlainDateOf(row["acquiredOn"])),
    ...optional("usefulLifeMonths", numberOf(row["usefulLifeMonths"])),
    ...optional("residualValue", amount("residualValue")),
    ...optional("depreciationRateBps", numberOf(row["depreciationRateBps"])),
    ...optional("disposedOn", optionalPlainDateOf(row["disposedOn"])),
    ...optional("disposalAmount", amount("disposalAmount")),
  };
}

function depreciationOf(value: unknown, fn: string): AssetDepreciation {
  const row = recordOf(value, fn);
  const currency = textOf(row["currency"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    assetId: textOf(row["assetId"]),
    periodStart: plainDateOf(row["periodStart"]),
    amount: moneyOrThrow(row["amount"], currency),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("entryId", optionalText(row["entryId"])),
  };
}

function moneyOrThrow(amount: unknown, currency: string): Money {
  const found = optionalMoneyOf(amount, currency);

  if (found === undefined) {
    throw new TypeError("a depreciation has no amount");
  }

  return found;
}

function assignmentOf(value: unknown, fn: string): AssetAssignment {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    assetId: textOf(row["assetId"]),
    assignee: {
      type: textOf(row["assigneeType"]),
      id: textOf(row["assigneeId"]),
    },
    assignedAt: requiredInstant(row["assignedAt"], "assignedAt"),
    ...optional("note", optionalText(row["note"])),
    ...optional("ownership", ownershipOf(row["ownership"])),
    ...optional("assignedBy", optionalText(row["assignedBy"])),
    ...optional("releasedAt", optionalInstant(row["releasedAt"])),
    ...optional(
      "expectedReturnOn",
      optionalPlainDateOf(row["expectedReturnOn"]),
    ),
    ...optional("conditionOut", optionalText(row["conditionOut"])),
    ...optional("conditionIn", optionalText(row["conditionIn"])),
    ...optional("acknowledgedAt", optionalInstant(row["acknowledgedAt"])),
  };
}

function periodOf(value: unknown, fn: string): AssetOwnershipPeriod {
  const row = recordOf(value, fn);
  const ownerType = optionalText(row["ownerType"]);
  const ownerId = optionalText(row["ownerId"]);

  return {
    id: textOf(row["id"]),
    assetId: textOf(row["assetId"]),
    startedAt: requiredInstant(row["startedAt"], "startedAt"),
    ...optional(
      "owner",
      ownerType === undefined || ownerId === undefined
        ? undefined
        : { type: ownerType, id: ownerId },
    ),
    ...optional("ownership", ownershipOf(row["ownership"])),
    ...optional("ownerName", optionalText(row["ownerName"])),
    ...optional("note", optionalText(row["note"])),
    ...optional("changedBy", optionalText(row["changedBy"])),
    ...optional("endedAt", optionalInstant(row["endedAt"])),
  };
}

function assetDetailOf(value: unknown, fn: string): AssetDetail {
  const row = recordOf(value, fn);
  const links = objectOf(row["links"]);
  const currency = optionalText(row["currency"]);

  const amount = (key: string): Money | undefined =>
    currency === undefined
      ? undefined
      : optionalMoneyOf(row[key], currency, key);

  return {
    ...assetOf(row, fn),
    locationPath: stepsOf(row["locationPath"], fn),
    links: {
      bookingResources: recordsOf(links["bookingResources"] ?? [], fn).map(
        (link) => ({ id: textOf(link["id"]), name: textOf(link["name"]) }),
      ),
      tasks: recordsOf(links["tasks"] ?? [], fn).map((link) => ({
        id: textOf(link["id"]),
        title: textOf(link["title"]),
      })),
      orderLines: lineRefsOf(links["orderLines"], fn),
      invoiceLines: lineRefsOf(links["invoiceLines"], fn),
      quoteLines: lineRefsOf(links["quoteLines"], fn),
    },
    parts: recordsOf(row["parts"] ?? [], fn).map((part) => assetOf(part, fn)),
    ...optional("accumulatedDepreciation", amount("accumulatedDepreciation")),
    ...optional("bookValue", amount("bookValue")),
  };
}

/**
 * Why a point or an area can't be written as GeoJSON: a latitude or longitude
 * out of range, or an area that is not a Polygon or MultiPolygon of closed
 * rings. Fails with `ASSETS_GEOMETRY_INVALID`.
 */
function geoError(input: {
  readonly point?: GeoPoint | null;
  readonly area?: GeoArea | null;
}): AsyncResult<never> | undefined {
  const problems = [
    ...(input.point ? checkGeoPoint(input.point) : []),
    ...(input.area ? checkGeoArea(input.area) : []),
  ];

  return problems.length === 0
    ? undefined
    : AsyncResult.err(
        dbError("invalid_input", problems.join("; "), {
          hint: "ASSETS_GEOMETRY_INVALID",
        }),
      );
}

/** Why a patch's amounts can't be written, as a failed result. */
function bookError(patch: AssetPatch): AsyncResult<never> | undefined {
  const amounts = [patch.acquisitionCost, patch.residualValue].map(
    (item) => item ?? undefined,
  );

  const error = amountsError(amounts.find(Boolean)?.currency, amounts);

  return error === undefined ? undefined : AsyncResult.err(error);
}

const distanceOf = (row: Readonly<Record<string, unknown>>): number =>
  Number(row["distanceMeters"] ?? 0);

/** The patch keys the SQL functions read, with a point split in two. */
function patchArg(
  patch: AssetLocationPatch | AssetPatch,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  const entries: [string, unknown][] = Object.entries(patch);

  for (const [key, value] of entries) {
    if (value === undefined) {
      continue;
    }

    if (key === "area" && isRecord(value)) {
      out["area"] = orientGeoArea(value);
      continue;
    }

    if (key === "point") {
      const point = isRecord(value) ? value : {};
      out["latitude"] = point["latitude"] ?? null;
      out["longitude"] = point["longitude"] ?? null;
      continue;
    }

    if (key === "acquisitionCost" || key === "residualValue") {
      // SAFETY: AssetPatch types these keys as Money or null.
      const amount = value as Money | null;
      out[key] = amount === null ? null : amountText(amount);

      if (amount !== null) {
        out["currency"] = amount.currency;
      }

      continue;
    }

    if (key === "acquiredOn") {
      out[key] = value === null ? null : String(value);
      continue;
    }

    out[key] = value;
  }

  return out;
}

/** The `assets` SQL module as typed calls. */
export function createAssets(options: AssetsOptions): Assets {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const list = (
    organizationId: string | null,
    filter: AssetListOptions,
  ): AsyncResult<readonly Asset[]> =>
    call(
      "list_assets",
      {
        tenant: organizationId,
        location_id: filter.locationId ?? null,
        include_sublocations: filter.includeSublocations ?? false,
        kind: filter.kind ?? null,
        status: filter.status ?? null,
        assignee_type: filter.assignee?.type ?? null,
        assignee_id: filter.assignee?.id ?? null,
        query: filter.query ?? null,
        before: instantArg(filter.before) ?? null,
        before_id: filter.beforeId ?? null,
        page_size: filter.pageSize ?? null,
      },
      (value) =>
        recordsOf(value, "list_assets").map((row) =>
          assetOf(row, "list_assets"),
        ),
    );

  const registry = entityList({
    entity: "asset",
    surface: assetListSurface,
    call,
    tenant,
    fn: "page_assets",
    rowOf: assetOf,
  });

  const client: Assets = {
    createLocation: (input) =>
      geoError(input) ??
      tenant().andThen((organizationId) =>
        call(
          "create_asset_location",
          {
            tenant: organizationId,
            kind: input.kind,
            name: input.name,
            parent_id: input.parentId ?? null,
            code: input.code ?? null,
            address: input.address ?? null,
            latitude: input.point?.latitude ?? null,
            longitude: input.point?.longitude ?? null,
            area: input.area === undefined ? null : orientGeoArea(input.area),
            metadata: input.metadata ?? null,
          },
          (value) => locationOf(value, "create_asset_location"),
        ),
      ),
    updateLocation: ({ locationId, patch }) =>
      geoError(patch) ??
      call(
        "update_asset_location",
        { location_id: locationId, patch: patchArg(patch) },
        (value) => locationOf(value, "update_asset_location"),
      ),
    archiveLocation: (locationId) =>
      call("archive_asset_location", { location_id: locationId }, (value) =>
        locationOf(value, "archive_asset_location"),
      ),
    restoreLocation: (locationId) =>
      call("restore_asset_location", { location_id: locationId }, (value) =>
        locationOf(value, "restore_asset_location"),
      ),
    location: (locationId) =>
      call("get_asset_location", { location_id: locationId }, (value) => {
        const row = recordOf(value, "get_asset_location");

        return {
          ...locationOf(row, "get_asset_location"),
          path: stepsOf(row["path"], "get_asset_location"),
          locations: Number(row["locations"] ?? 0),
          assets: Number(row["assets"] ?? 0),
        };
      }),
    locations: (filter = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_asset_locations",
          {
            tenant: organizationId,
            parent_id: filter.parentId ?? null,
            include_archived: filter.includeArchived ?? false,
            page_size: filter.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_asset_locations").map((row) =>
              locationOf(row, "list_asset_locations"),
            ),
        ),
      ),
    createAsset: (input) =>
      geoError(input) ??
      tenant().andThen((organizationId) =>
        call(
          "create_asset",
          {
            tenant: organizationId,
            kind: input.kind ?? null,
            name: input.name,
            location_id: input.locationId ?? null,
            tag: input.tag ?? null,
            serial_number: input.serialNumber ?? null,
            latitude: input.point?.latitude ?? null,
            longitude: input.point?.longitude ?? null,
            metadata: input.metadata ?? null,
          },
          (value) => assetOf(value, "create_asset"),
        ),
      ),
    updateAsset: ({ assetId, patch }) =>
      geoError(patch) ??
      bookError(patch) ??
      call(
        "update_asset",
        { asset_id: assetId, patch: patchArg(patch) },
        (value) => assetOf(value, "update_asset"),
      ),
    asset: (assetId) =>
      call("get_asset", { asset_id: assetId }, (value) =>
        assetDetailOf(value, "get_asset"),
      ),
    page: registry.page,
    facets: registry.facets,
    count: registry.count,
    assignedTo: ({ assignee, ...filter }) =>
      list(null, {
        assignee: { type: assignee.type, id: assignee.id },
        ...optional("pageSize", filter.pageSize),
      }),
    assign: ({ assetId, assignee, ...assign }) =>
      call(
        "assign_asset",
        {
          asset_id: assetId,
          assignee_type: assignee.type,
          assignee_id: assignee.id,
          note: assign.note ?? null,
          ...optional(
            "expected_return_on",
            assign.expectedReturnOn?.toString(),
          ),
          ...optional("condition_out", assign.conditionOut),
        },
        (value) => assetOf(value, "assign_asset"),
      ),
    release: (input) => {
      const release = typeof input === "string" ? { assetId: input } : input;

      return call(
        "release_asset",
        {
          asset_id: release.assetId,
          ...optional("condition_in", release.conditionIn),
        },
        (value) => assetOf(value, "release_asset"),
      );
    },
    acknowledge: (assetId) =>
      call("acknowledge_asset_assignment", { asset_id: assetId }, (value) =>
        assignmentOf(value, "acknowledge_asset_assignment"),
      ),
    ownershipHistory: ({ assetId, ...filter }) =>
      call(
        "asset_ownership_history",
        { asset_id: assetId, page_size: filter.pageSize ?? null },
        (value) =>
          recordsOf(value, "asset_ownership_history").map((row) =>
            periodOf(row, "asset_ownership_history"),
          ),
      ),
    ownerAt: ({ assetId, at }) =>
      client
        .ownershipHistory({ assetId, pageSize: 500 })
        .andThen((periods) => AsyncResult.ok(ownerAt(periods, at))),
    ...vehicleClient(call, tenant),
    ownedBy: ({ owner, at, pageSize }) =>
      call(
        "assets_owned_by",
        {
          owner_id: owner.id,
          owner_type: owner.type ?? null,
          at: instantArg(at) ?? null,
          page_size: pageSize ?? null,
        },
        (value) =>
          recordsOf(value, "assets_owned_by").map((row) => ({
            ...assetOf(row, "assets_owned_by"),
            period: periodOf(row["period"], "assets_owned_by"),
          })),
      ),
    transfer: ({ assetId, ownership, owner, note, effectiveAt }) =>
      call(
        "transfer_asset",
        {
          asset_id: assetId,
          ownership,
          owner_type: owner?.type ?? null,
          owner_id: owner?.id ?? null,
          note: note ?? null,
          effective_at: instantArg(effectiveAt) ?? null,
        },
        (value) => assetOf(value, "transfer_asset"),
      ),
    recordOwnershipPeriod: (input) =>
      call(
        "record_asset_ownership_period",
        {
          asset_id: input.assetId,
          ownership: input.ownership,
          started_at: instantArg(input.startedAt) ?? null,
          ended_at: instantArg(input.endedAt) ?? null,
          owner_id: input.ownerId ?? null,
          owner_name: input.ownerName ?? null,
          note: input.note ?? null,
        },
        (value) => periodOf(value, "record_asset_ownership_period"),
      ),
    merge: ({ keepId, dropId }) =>
      call("merge_assets", { keep_id: keepId, drop_id: dropId }, (value) =>
        assetOf(value, "merge_assets"),
      ),
    setParent: ({ assetId, parentId }) =>
      call(
        "set_asset_parent",
        { asset_id: assetId, parent_id: parentId },
        (value) => assetOf(value, "set_asset_parent"),
      ),
    assignments: ({ assetId, ...filter }) =>
      call(
        "asset_assignment_history",
        { asset_id: assetId, page_size: filter.pageSize ?? null },
        (value) =>
          recordsOf(value, "asset_assignment_history").map((row) =>
            assignmentOf(row, "asset_assignment_history"),
          ),
      ),
    near: (near) =>
      tenant().andThen((organizationId) =>
        call(
          "assets_near",
          {
            tenant: organizationId,
            latitude: near.latitude,
            longitude: near.longitude,
            radius_meters: near.radiusMeters,
            kind: near.kind ?? null,
            page_size: near.pageSize ?? null,
          },
          (value) => {
            const row = recordOf(value, "assets_near");

            return {
              assets: recordsOf(row["assets"], "assets_near").map((item) => ({
                ...assetOf(item, "assets_near"),
                distanceMeters: distanceOf(item),
              })),
              locations: recordsOf(row["locations"], "assets_near").map(
                (item) => ({
                  ...locationOf(item, "assets_near"),
                  distanceMeters: distanceOf(item),
                }),
              ),
            };
          },
        ),
      ),
    locationsAt: (point) =>
      tenant().andThen((organizationId) =>
        call(
          "asset_locations_at",
          {
            tenant: organizationId,
            latitude: point.latitude,
            longitude: point.longitude,
          },
          (value) =>
            recordsOf(value, "asset_locations_at").map((row) =>
              locationOf(row, "asset_locations_at"),
            ),
        ),
      ),
    depreciations: ({ assetId, ...filter }) =>
      call(
        "list_asset_depreciations",
        { asset_id: assetId, page_size: filter.pageSize ?? null },
        (value) =>
          recordsOf(value, "list_asset_depreciations").map((row) =>
            depreciationOf(row, "list_asset_depreciations"),
          ),
      ),
    dispose: ({ assetId, disposal }) =>
      call(
        "dispose_asset",
        {
          asset_id: assetId,
          disposed_on: disposal.on.toString(),
          amount: disposal.proceeds ? amountText(disposal.proceeds) : "0",
          currency: disposal.proceeds?.currency ?? null,
        },
        (value) => assetDetailOf(value, "dispose_asset"),
      ),
    runDepreciation: (run = {}) =>
      call(
        "run_asset_depreciation",
        {
          tenant: run.organizationId ?? null,
          until: run.until?.toString() ?? null,
        },
        (value) => {
          const row = recordOf(value, "run_asset_depreciation");

          return {
            until: plainDateOf(row["until"]),
            assets: Number(row["assets"] ?? 0),
            months: Number(row["months"] ?? 0),
          };
        },
      ),
    link: ({ target, assetId }) =>
      call(
        "set_asset_link",
        { target_type: target.type, target_id: target.id, asset_id: assetId },
        () => ({ type: target.type, id: target.id, assetId }),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "assets",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
